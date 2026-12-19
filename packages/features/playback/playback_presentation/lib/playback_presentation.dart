import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show
        AppLifecycleState,
        BuildContext,
        FocusManager,
        FocusNode,
        State,
        StatefulWidget,
        StatelessWidget,
        ValueKey,
        Widget,
        WidgetsBinding,
        WidgetsBindingObserver;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder, BlocConsumer;
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_domain/subtitle_matching.dart';

part 'overlay.dart';
part 'stream_message.dart';
part 'next_episode.dart';
part 'media_controls.dart';
part 'subtitle_search.dart';

String _subtitleRetirement(TrackResult failure) =>
    failure == TrackResult.subtitleOff
    ? 'Couldn’t turn off the previous subtitles. Retry playback or exit.'
    : 'Couldn’t confirm subtitles are off. Retry playback or exit.';

String _displayError(VideoProblem problem) =>
    'Video output failed (${problem.code}). Retry playback or exit.';

sealed class _PlayerCommand {}

enum _Control implements _PlayerCommand { play, advance, startOver }

final class _Seek implements _PlayerCommand {
  _Seek(this.target, this.owner);
  final Duration target;
  final Object owner;
}

final class _Playback implements _PlayerCommand {
  _Playback(this.paused, this.owner);
  final bool? paused;
  final Object owner;
}

const _opening = (
  phase: OnDemandPhase.loading,
  resumeFailure: null,
  position: Duration.zero,
  duration: null,
  seek: false,
  information: null,
);

final class _OnDemandPlayer extends Bloc<Object, OnDemandProgress> {
  _OnDemandPlayer(
    this.watch,
    this.item,
    this.allowed,
    this._restart,
    this._media,
  ) : _session = watch.episodes.session,
      super(_opening) {
    on<OnDemandProgress>((progress, emit) {
      // A host stop can precede the database notification, or the relock
      // write may fail. Never paint a late frame from that session.
      if (!currentSession &&
          !_revoked &&
          progress.phase != OnDemandPhase.cancelled)
        return;
      if (!_revoked || progress.phase == OnDemandPhase.denied) {
        _syncControls(progress);
        emit(progress);
      }
    });
    on<_PlayerCommand>((event, emit) {
      if (!_validate()) return;
      final current = state;
      try {
        switch (event) {
          case _Control.advance:
          case _Control.startOver:
          case _Control.play:
            if (event == _Control.advance) {
              final next = _pending;
              _pending = null;
              if (next == null || !currentSession) return;
              item = next;
            }
            _releaseControls();
            _subscription?.cancel();
            emit(_opening);
            final restart =
                _restart ||
                event == _Control.startOver ||
                current.phase == OnDemandPhase.ended &&
                    event != _Control.advance ||
                current.resumeFailure?.step == ResumeStep.restart;
            _restart = false;
            final stream = watch.start(
              restart ? item.fromStart() : item,
              allowed,
            );
            _session = watch.episodes.session;
            final session = _session;
            _subscription = stream.listen(
              (value) {
                if (!isClosed && session == _session) add(value);
              },
              onDone: () {
                if (!isClosed && session == _session && !currentSession) {
                  _releaseControls();
                }
              },
            );
          case _Playback(:final paused, :final owner):
            if (owner == _owner) watch.toggle(current, paused: paused);
          case _Seek(:final target, :final owner):
            if (owner == _owner) watch.seek(current, target);
        }
      } catch (_) {
        _releaseControls();
        watch.stop();
        emit((
          phase: OnDemandPhase.failed,
          resumeFailure: null,
          position: Duration.zero,
          duration: null,
          seek: false,
          information: null,
        ));
      }
    });
    _access = watch.accessChanges.listen((_) => _validate());
  }

  final MediaControlsFactory? _media;
  MediaControls? _binding;
  MediaControlProblem? _registration;
  Object? _owner;
  int? _generation;
  GcSeekController? _timeline;

  void _releaseControls() {
    if (_owner == null) return;
    _owner = null;
    _generation = null;
    _binding?.close();
    _binding = null;
    _registration = null;
    _timeline?.dispose();
    _timeline = null;
  }

  void _syncControls(OnDemandProgress progress) {
    final phase = progress.phase;
    final generation = progress.information?.generation;
    // Buffering deliberately hides metadata. A missing information object
    // does not mean a replacement title or a new system media session.
    if (phase == OnDemandPhase.buffering &&
        (generation == null || generation == _generation)) {
      _timeline?.buffering();
      if (state.phase != OnDemandPhase.buffering) {
        _binding?.update(state.phase == OnDemandPhase.paused, false);
      }
      return;
    }
    if (phase != OnDemandPhase.playing && phase != OnDemandPhase.paused) {
      _releaseControls();
      return;
    }
    if (generation != _generation) _releaseControls();
    if (_owner == null) {
      if (!_validate()) return;
      _generation = generation;
      final owner = _owner = Object();
      final timeline = _timeline = GcSeekController(
        step: WatchOnDemand.skip,
        onSeek: (target) {
          if (owner == _owner && !isClosed) add(_Seek(target, owner));
        },
      );
      // A late platform callback must fail closed, even when a replacement
      // episode happens to have the same duration, track IDs or title.
      bool active() =>
          owner == _owner &&
          _validate() &&
          state.phase != OnDemandPhase.buffering;
      try {
        _binding = _media?.call((
          playback: (paused) {
            if (active()) add(_Playback(paused, owner));
          },
          skip: (forward) {
            if (active()) timeline.tap(forward);
          },
          seek: (forward, pressed) {
            if (!active()) return;
            if (pressed) {
              timeline.begin(GcSeekSource.system, forward);
            } else {
              timeline.end(GcSeekSource.system, forward);
            }
          },
        ));
      } on MediaControlProblem catch (problem) {
        _registration = problem;
      } catch (_) {
        _registration = MediaControlProblem.unknown;
      }
    }
    _timeline!.report(
      position: progress.position,
      total: progress.seekLimit ?? Duration.zero,
    );
    _binding?.update(phase == OnDemandPhase.paused, progress.seekLimit != null);
  }

  late final StreamSubscription<void> _access;
  bool _revoked = false;

  // A failed or completed stream can still offer Retry or Play now.
  // Retire the route permanently, including any queued action, on relock.
  bool _validate() {
    if (_revoked || isClosed) return false;
    try {
      if (currentSession && allowed()) return true;
    } catch (_) {
      // An unreadable selection cannot grant access.
    }
    _revoked = true;
    _releaseControls();
    _pending = null;
    if (currentSession) watch.stop();
    add((
      phase: OnDemandPhase.denied,
      resumeFailure: null,
      position: Duration.zero,
      duration: null,
      seek: false,
      information: null,
    ));
    return false;
  }

  bool _restart;
  final WatchOnDemand watch;
  int _session;
  OnDemandTarget item;
  OnDemandTarget? _pending;
  bool get currentSession => !isClosed && _session == watch.episodes.session;
  void advance(OnDemandTarget next) {
    if (!currentSession || _pending != null) return;
    _pending = next;
    add(_Control.advance);
  }

  final bool Function() allowed;
  StreamSubscription<OnDemandProgress>? _subscription;
  @override
  Future<void> close() async {
    _releaseControls();
    unawaited(_access.cancel());
    _subscription?.cancel();
    if (currentSession) watch.stop();
    await super.close();
  }
}

String _resumeMessage(ResumeFailure failure) {
  final explanation = switch (failure.step) {
    ResumeStep.read => 'Couldn’t read watch progress.',
    ResumeStep.open => 'Couldn’t open watch progress.',
    ResumeStep.restart => 'Couldn’t clear the saved position.',
    ResumeStep.unavailable => 'Seeking is unavailable.',
    ResumeStep.timeout => 'Timed out reaching the saved position.',
    ResumeStep.rejected => 'The player rejected the saved position.',
    ResumeStep.ended => 'Playback ended before the saved position.',
    ResumeStep.interrupted => 'Playback stopped while resuming.',
    ResumeStep.unknown => 'Couldn’t resume from the saved position.',
  };
  return '$explanation (${failure.code})';
}

Widget _stopped(void Function() close, String title, {String? message}) =>
    GcBack(
      onBack: close,
      child: GcPage(
        title: title,
        body: GcForm(
          children: [
            if (message != null) GcStatus(message: message),
            GcButton(label: 'Exit playback', autofocus: true, onPressed: close),
          ],
        ),
      ),
    );

Future<void> showOnDemand(
  BuildContext context,
  WatchOnDemand watch,
  OnDemandTarget item,
  GcVideoSurface surface,
  bool Function() allowed, {
  bool restart = false,
  EpisodeSequence? episodes,
}) async {
  final media = context.findAncestorWidgetOfExactType<PlaybackMediaScope>();
  final player = _OnDemandPlayer(watch, item, allowed, restart, media?.connect);
  final aspect = PlaybackAspect();
  try {
    player.add(_Control.play);
    await GcTheatre.open(
      context,
      (close) => BlocBuilder<_OnDemandPlayer, OnDemandProgress>(
        bloc: player,
        builder: (_, progress) {
          if (player._revoked) {
            scheduleMicrotask(close);
            return const GcStatus(message: 'Playback stopped.');
          }
          if (!player.currentSession)
            return _stopped(close, 'Playback stopped.');
          final phase = progress.phase;
          if (phase == OnDemandPhase.ended &&
              player.item.episode != null &&
              episodes != null) {
            return _EpisodeEnd(
              key: ValueKey(player.item.selectionToken),
              player: player,
              episodes: episodes,
              exit: close,
            );
          }
          final problem = progress.resumeFailure;
          final kind = item.episode == null ? 'movie' : 'episode';
          final videoProblem = phase.videoProblem;
          final retirement = switch (phase) {
            OnDemandPhase.subtitleOff => TrackResult.subtitleOff,
            OnDemandPhase.subtitleOffUnconfirmed =>
              TrackResult.subtitleOffUnconfirmed,
            _ => null,
          };
          final issue = phase.terminal ? watch.streamProblem : null;
          // A missing Location supplied no destination. Only a fresh user
          // choice can ask the original provider again, with access rechecked.
          final incomplete =
              phase == OnDemandPhase.redirectBlocked &&
              issue?.stage == StreamStage.response &&
              (issue?.cause == StreamCause.missingRedirect ||
                  issue?.cause == StreamCause.emptyRedirect);
          // Explicit backoff, rate limits and client denials have separate
          // causes. A 408 or server error can offer a manual retry.
          final retryableResponse =
              phase == OnDemandPhase.refused &&
              issue?.stage == StreamStage.response &&
              (issue?.cause == StreamCause.server ||
                  issue?.cause == StreamCause.interrupted);
          // A rejected byte range cannot be replayed. Keep the checkpoint
          // until the viewer explicitly chooses a fresh start after _validate.
          final startOnly =
              phase == OnDemandPhase.refused &&
              issue?.operation == StreamOperation.resume &&
              issue?.stage == StreamStage.response &&
              issue?.cause == StreamCause.unsatisfiedRange;
          final resumeInterrupted =
              issue?.operation == StreamOperation.resume &&
              (incomplete ||
                  phase == OnDemandPhase.failed &&
                      (issue?.cause == StreamCause.missingValidator ||
                          issue?.cause == StreamCause.interrupted ||
                          issue?.cause == StreamCause.range ||
                          issue?.cause == StreamCause.representation));
          final message = retirement != null
              ? '${_subtitleRetirement(retirement)} (${retirement.code})'
              : issue != null
              ? _streamMessage(issue)
              : videoProblem != null
              ? _displayError(videoProblem)
              : switch (phase) {
                  OnDemandPhase.subtitleTimeout =>
                    'Subtitle switch timed out. Retry playback or exit. (${TrackResult.subtitleTimeout.code})',
                  OnDemandPhase.loading => 'Opening $kind…',
                  OnDemandPhase.buffering => 'Buffering…',
                  OnDemandPhase.failed =>
                    problem == null
                        ? 'Couldn’t play this $kind.'
                        : _resumeMessage(problem),
                  OnDemandPhase.denied => 'Access to this $kind is restricted.',
                  OnDemandPhase.redirectBlocked => 'Guidecast couldn’t verify the stream address. Contact your provider. (N0001)',
                  OnDemandPhase.rejected => 'Provider login rejected.',
                  OnDemandPhase.refused =>
                    'The server refused playback. Try again later. (N0013)',
                  OnDemandPhase.cancelled => 'Playback stopped.',
                  OnDemandPhase.unsupported => 'Unsupported video format.',
                  OnDemandPhase.ended =>
                    item.episode == null ? 'Movie ended.' : 'Episode ended.',
                  _ => null,
                };
          final timeline = progress.seekLimit == null ? null : player._timeline;
          final owner = player._owner;
          void playback(bool? paused) {
            if (owner != null && !player.isClosed)
              player.add(_Playback(paused, owner));
          }

          return AspectPlayback(
            playing: phase == OnDemandPhase.playing,
            playback: message == null ? playback : null,
            systemMedia: player._binding != null,
            aspect: aspect,
            timeline: timeline == null
                ? null
                : GcSeekBar(key: ValueKey(owner), controller: timeline),
            surface: surface,
            exit: close,
            message: message,
            information: progress.information,
            selectTrack: watch.selectTrack,
            timing: watch.timing,
            search: message == null && progress.information != null
                ? () => player._validate()
                      ? watch.openSubtitleSearch(progress.information!)
                      : null
                : null,
            announceEveryTune: false,
            terminal: phase.terminal,
            controls: (primary) => [
              if (incomplete ||
                  retryableResponse ||
                  phase == OnDemandPhase.failed ||
                  phase == OnDemandPhase.ended ||
                  retirement != null ||
                  phase == OnDemandPhase.subtitleTimeout ||
                  videoProblem != null ||
                  problem != null)
                GcButton(
                  label: phase == OnDemandPhase.ended ? 'Replay' : 'Retry',
                  focusNode: primary,
                  onPressed: () => player.add(_Control.play),
                ),
              if (startOnly ||
                  resumeInterrupted ||
                  problem != null && problem.step != ResumeStep.restart)
                GcButton(
                  label: 'Start over',
                  focusNode: startOnly ? primary : null,
                  onPressed: () => player.add(_Control.startOver),
                ),
              if (message == null) ...[
                if (player._registration case final failure?)
                  GcStatus(
                    kind: GcStatusKind.error,
                    message: '${failure.guidance} (${failure.code})',
                  ),
                GcButton(
                  key: const ValueKey('pause-playback'),
                  label: phase == OnDemandPhase.paused ? 'Resume' : 'Pause',
                  focusNode: primary,
                  onPressed: () => playback(null),
                ),
                if (timeline != null) ...[
                  for (final forward in [false, true])
                    GcSeekButton(
                      key: ValueKey((owner, forward)),
                      label: forward ? 'Forward 10 seconds' : 'Back 10 seconds',
                      controller: timeline,
                      forward: forward,
                    ),
                ],
              ],
            ],
          );
        },
      ),
    );
  } finally {
    // Stop synchronously and restore the opener independently of Bloc cleanup.
    unawaited(player.close());
    unawaited(aspect.close());
  }
}

typedef _LiveState = ({
  Object selection,
  Object generation,
  LiveStatus status,
  PlaybackInformation? information,
});

String _liveFailure(PlaybackSession session) {
  if (session.reconnectProblem case final problem?) {
    final reason = switch (problem) {
      LiveReconnectProblem.providerHostChanged => 'The provider changed media servers and the channel could not reconnect.',
      LiveReconnectProblem.redirectBlocked =>
        'Guidecast blocked a new stream redirect for your safety.',
    };
    return '$reason (${problem.code}) Retry or choose another channel.';
  }
  final issues = session.incompatibilities;
  if (issues.isEmpty)
    return 'Unable to play this channel. Playback requires a connection to your provider.';
  String explain(LiveIncompatibility issue) {
    final format = issue.format == LiveFormat.hls ? 'HLS' : 'MPEG-TS';
    final subject = issue.operation == LiveOperation.refresh
        ? '$format refresh'
        : format;
    final reason = switch (issue.cause) {
      LiveCause.unknown when issue.operation == LiveOperation.player =>
        'stopped playing',
      LiveCause.unknown => 'could not start',
      LiveCause.missing => 'stream was not found',
      LiveCause.mediaType => 'format is unsupported',
      LiveCause.masterPlaylist => 'needs a simpler playlist',
      LiveCause.oversized => 'playlist is too large',
      LiveCause.invalidEncoding => 'playlist text is unreadable',
      LiveCause.invalidHeader => 'playlist header is invalid',
      LiveCause.invalidSequence => 'playlist order is invalid',
      LiveCause.invalidTargetDuration => 'playlist timing is invalid',
      LiveCause.targetLimit => 'segments are too long',
      LiveCause.missingDuration => 'segment duration is missing',
      LiveCause.missingSegment => 'segment is missing',
      LiveCause.afterEnd => 'playlist continues after its end',
      LiveCause.empty => 'playlist is empty',
      LiveCause.alternateRendition => 'has unsupported alternate streams',
      LiveCause.key => 'has unsupported key settings',
      LiveCause.byteRange => 'needs unsupported byte ranges',
      LiveCause.discontinuity => 'has unsupported stream breaks',
      LiveCause.initMap => 'needs an unsupported initial segment',
      LiveCause.unknownFeature => 'has an unsupported playlist feature',
      LiveCause.trackLimit => 'has too many tracks',
      LiveCause.frameLimit => 'picture is too large',
      LiveCause.emptyInput => 'received no media data',
      LiveCause.playerError => 'player reported a startup error',
      LiveCause.startupTimeout => 'timed out before playback',
      LiveCause.earlyEnd => 'ended before playback began',
    };
    return '$subject $reason (${issue.code}).';
  }

  return "${issues.map(explain).join(' ')} Try another channel.";
}

bool _terminal(LiveStatus status) => switch (status) {
  LiveStatus.failed ||
  LiveStatus.rejected ||
  LiveStatus.blocked ||
  LiveStatus.redirectBlocked ||
  LiveStatus.providerLimit => true,
  _ => false,
};

final class _LiveBloc extends Cubit<_LiveState> {
  _LiveBloc(this.session, this.transferred)
    : super((
        selection: session.selection,
        generation: session.generation,
        status: session.status,
        information: null,
      )) {
    _states = session.states.listen((status) {
      if (status == session.status && !isClosed) {
        if (status != LiveStatus.playing) _pictureGeneration = null;
        emit((
          selection: session.selection,
          generation: session.generation,
          status: status,
          information: hasPicture ? session.information : null,
        ));
      }
    });
  }

  final PlaybackSession session;
  final bool Function()? transferred;
  late final StreamSubscription<LiveStatus> _states;
  Object? _pictureGeneration;
  bool get hasPicture => _pictureGeneration == session.generation;

  // Starting the audio clock does not mean a picture has arrived. Do not
  // announce information (which consumes Back) before that first picture.
  void firstPicture(Object generation) {
    if (isClosed || hasPicture || !session.confirmPicture(generation)) return;
    _pictureGeneration = generation;
    emit((
      selection: session.selection,
      generation: generation,
      status: session.status,
      information: session.information,
    ));
  }

  @override
  Future<void> close() async {
    final states = _states.cancel();
    if (transferred?.call() != true) session.stop();
    await Future.wait([states, super.close()]);
  }
}

/// Shared only by the Search result and the normal guide in one library.
/// Copy the selected shape, never a bloc that the old route will dispose.
final class LiveBrowserHandoff {
  ({Object generation, GcPictureShape shape})? _pending;

  PlaybackAspect _take(PlaybackSession session) {
    final saved = _pending;
    _pending = null;
    return saved != null && saved.generation == session.generation
        ? PlaybackAspect._restore(saved.shape)
        : PlaybackAspect();
  }
}

/// The guide owns the tune. The modal only borrows its video surface.
class LiveBrowser extends StatefulWidget {
  const LiveBrowser({
    super.key,
    required this.session,
    required this.surface,
    required this.channels,
    required this.openSettings,
    this.directory,
    this.favourite,
    this.showGroup,
    this.searchAccess,
    this.transferred,
    this.handoff,
    this.now = DateTime.now,
  });
  final PlaybackSession session;
  final ChannelDirectory? directory;
  final Widget Function(String id, String title)? favourite;
  final Future<bool> Function(BuildContext, String, bool Function())? showGroup;
  final bool Function(String id, String label)? searchAccess;

  /// The normal guide assumes ownership only after an explicit group choice.
  final bool Function()? transferred;
  final LiveBrowserHandoff? handoff;
  final DateTime Function() now;
  final GcVideoSurface surface;
  final Widget Function(
    void Function(String, String, {bool fullScreen}),
    GcVideoSurface?,
  )
  channels;
  final void Function() openSettings;

  @override
  State<LiveBrowser> createState() => _BrowserState();
}

class _BrowserState extends State<LiveBrowser> {
  late final _bloc = _LiveBloc(widget.session, widget.transferred);
  late PlaybackAspect _aspect =
      widget.handoff?._take(widget.session) ?? PlaybackAspect();
  ChannelSwitching? _switching;
  bool _presenting = false;
  bool _dismissedPending = false;

  @override
  void dispose() {
    _switching?.dispose();
    unawaited(_bloc.close());
    unawaited(_aspect.close());
    super.dispose();
  }

  void _select(String id, String label, {bool fullScreen = false}) {
    if (_presenting || !mounted) return;
    _dismissedPending = false;
    final session = widget.session;
    final access = widget.searchAccess;
    final transferred = widget.transferred;
    if (access != null && !access(id, label)) return;
    if (SelectProgramme.expands(session, id)) {
      unawaited(_expand());
    } else {
      // Reconnect and retry use the existing selection. Only an explicit
      // new tune replaces its store, isolating queued choices from any prior item.
      unawaited(_aspect.close());
      _aspect = PlaybackAspect();
      session.tune(
        access == null
            ? LiveChannel(id, label: label)
            : LiveChannel.fromSearch(
                id,
                label: label,
                current: () =>
                    (mounted || transferred?.call() == true) &&
                    access(id, label),
              ),
      );
      if (fullScreen) unawaited(_expand());
    }
  }

  Widget _picture(BuildContext context) {
    final session = widget.session;
    final channel = session.channelLabel ?? 'Live TV';
    if (session.status == LiveStatus.loading ||
        session.status == LiveStatus.reconnecting) {
      return GcVideoPicture.placeholder(channel);
    }
    final surface = widget.surface(context);
    if (session.status != LiveStatus.playing || _bloc.hasPicture)
      return surface;
    final generation = session.generation;
    void ready() {
      if (!mounted ||
          session.generation != generation ||
          session.status != LiveStatus.playing)
        return;
      _dismissedPending = false;
      _bloc.firstPicture(generation);
    }

    if (surface is GcVideoPicture) {
      return GcVideoPicture(
        key: surface.key,
        feed: surface.feed,
        waiting: 'Waiting for picture… $channel',
        onFirstImage: ready,
      );
    }
    // Fixed surfaces are available as soon as the host supplies them.
    scheduleMicrotask(ready);
    return surface;
  }

  Future<void> _expand() async {
    if (_presenting || !mounted || widget.session.status == LiveStatus.idle)
      return;
    _dismissedPending = false;
    setState(() => _presenting = true);
    var settings = false;
    final session = widget.session;
    final directory = widget.directory;
    final switching = _switching = directory == null
        ? null
        : ChannelSwitching(
            session,
            directory,
            now: widget.now,
            onSwitch: () {
              unawaited(_aspect.close());
              _aspect = PlaybackAspect();
            },
          );
    try {
      await GcTheatre.open(
        context,
        (close) => BlocBuilder<_LiveBloc, _LiveState>(
          bloc: _bloc,
          builder: (_, state) {
            // A lifecycle stop can precede the modal's first subscription.
            // Check the session on the initial frame as well as later updates.
            if (!mounted || session.status == LiveStatus.idle) {
              // Defer navigation until the synchronous build has completed.
              scheduleMicrotask(close);
              return const GcStatus(message: 'Playback stopped.');
            }
            if (session.restriction case final reason?) {
              final message = switch (reason) {
                LiveAccessFailure.unavailable => 'Channel no longer available.',
                LiveAccessFailure.invalid => 'Invalid channel record.',
                LiveAccessFailure.busy => 'Library busy. Try again later.',
                LiveAccessFailure.closed => 'Library closed. Reopen the app.',
                LiveAccessFailure.finished => 'Channel check expired.',
                LiveAccessFailure.storage => 'Couldn’t read library storage.',
                LiveAccessFailure.migration => 'Library update failed.',
                LiveAccessFailure.unknown => 'Couldn’t check channel access.',
              };
              return _stopped(
                close,
                'Stream refused',
                message: '$message (${reason.code}) Return to the library.',
              );
            }
            final status = state.status;
            final generation = session.generation;
            // A pointer held across a tune must never activate the action
            // that replaced it, including a retry or a different channel.
            ValueKey<Object> action(String name) =>
                ValueKey((name, generation));
            final channel = session.channelId;
            return AspectPlayback(
              showGroup:
                  status == LiveStatus.playing &&
                      channel != null &&
                      widget.showGroup != null
                  ? (context) async {
                      final moved = await widget.showGroup!(
                        context,
                        channel,
                        () =>
                            mounted &&
                            _presenting &&
                            session.generation == generation &&
                            session.channelId == channel &&
                            session.status == LiveStatus.playing,
                      );
                      if (moved &&
                          mounted &&
                          widget.transferred?.call() == true) {
                        widget.handoff?._pending = (
                          generation: generation,
                          shape: _aspect.state,
                        );
                      }
                      return moved;
                    }
                  : null,
              favourite: status == LiveStatus.playing && channel != null
                  ? widget.favourite?.call(
                      channel,
                      session.channelLabel ?? channel,
                    )
                  : null,
              playing: status == LiveStatus.playing,
              aspect: _aspect,
              information: state.information,
              switching: switching,
              selectTrack: session.selectTrack,
              surface: _picture,
              exit: () {
                switching?.dispose();
                _dismissedPending =
                    !_bloc.hasPicture && !_terminal(session.status);
                close();
              },
              message: session.streamProblem != null
                  ? _streamMessage(session.streamProblem!)
                  : switch (status) {
                      LiveStatus.loading => 'Connecting to channel…',
                      LiveStatus.playing || LiveStatus.idle => null,
                      LiveStatus.reconnecting => 'Reconnecting…',
                      LiveStatus.rejected =>
                        'Login rejected. Check your provider account.',
                      LiveStatus.redirectBlocked => 'Guidecast couldn’t verify the new stream address. Contact your provider. (N0001)',
                      LiveStatus.providerLimit => 'The streaming server is limiting requests. Try again later.',
                      LiveStatus.blocked =>
                        'Stream refused. Check your server settings.',
                      LiveStatus.failed =>
                        session.videoProblem != null
                            ? _displayError(session.videoProblem!)
                            : _liveFailure(session),
                    },
              terminal: _terminal(status),
              controls: (primary) => [
                if (status == LiveStatus.failed)
                  GcButton(
                    key: action('retry'),
                    label: 'Retry',
                    focusNode: primary,
                    onPressed: () {
                      switching?.cancel();
                      session.retry();
                    },
                  ),
                if (switching != null &&
                    (!_terminal(status) || status == LiveStatus.failed)) ...[
                  GcButton(
                    key: action('up'),
                    label: 'Channel up',
                    focusNode: status == LiveStatus.failed ? null : primary,
                    onPressed: () => switching.step(forward: false),
                  ),
                  GcButton(
                    key: action('down'),
                    label: 'Channel down',
                    onPressed: () => switching.step(forward: true),
                  ),
                  if (switching.canReturn)
                    GcButton(
                      key: action('previous'),
                      label: 'Previous channel',
                      onPressed: switching.previous,
                    ),
                ],
                if (status == LiveStatus.rejected)
                  GcButton(
                    key: action('account'),
                    label: 'Account settings',
                    focusNode: primary,
                    onPressed: () {
                      settings = true;
                      close();
                    },
                  ),
              ],
            );
          },
        ),
      );
    } finally {
      switching?.dispose();
      _switching = null;
      if (!_dismissedPending && _terminal(session.status)) session.stop();
      if (mounted) setState(() => _presenting = false);
    }
    if (settings && mounted) widget.openSettings();
  }

  @override
  Widget build(BuildContext context) => BlocConsumer<_LiveBloc, _LiveState>(
    bloc: _bloc,
    listener: (_, state) {
      // A failure after Back belongs to the preview. Selecting the same
      // channel again opens the usual recovery actions without retuning.
      if (!_dismissedPending &&
          state.status == widget.session.status &&
          _terminal(state.status)) {
        unawaited(_expand());
      }
    },
    builder: (_, state) => widget.channels(
      _select,
      _presenting
          ? null
          : switch (state.status) {
              LiveStatus.playing => _aspect.state.preview(_picture),
              LiveStatus.loading => (_) => const GcStatus(
                message: 'Connecting to channel…',
              ),
              LiveStatus.reconnecting => (_) => const GcStatus(
                message: 'Reconnecting…',
              ),
              _ when _dismissedPending && _terminal(state.status) =>
                (_) => const GcStatus(
                  message: 'Playback stopped. Select the channel for options.',
                ),
              _ => null,
            },
    ),
  );
}
