import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, FocusNode, State, StatefulWidget, Widget;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder, BlocConsumer;
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';

part 'overlay.dart';

enum _Control { play, toggle, rewind, forward }

const _opening = (
  phase: OnDemandPhase.loading,
  position: Duration.zero,
  seek: false,
  information: null,
);

final class _OnDemandPlayer extends Bloc<Object, OnDemandProgress> {
  _OnDemandPlayer(this.watch, this.item, this.allowed) : super(_opening) {
    on<OnDemandProgress>((progress, emit) {
      emit(progress);
    });
    on<_Control>((event, emit) {
      final current = state;
      try {
        switch (event) {
          case _Control.play:
            _subscription?.cancel();
            emit(_opening);
            _subscription = watch.start(item, allowed).listen((value) {
              if (!isClosed) add(value);
            });
          case _Control.toggle:
            watch.toggle(current);
          case _Control.rewind:
          case _Control.forward:
            watch.jump(current, event == _Control.forward);
        }
      } catch (_) {
        watch.stop();
        emit((
          phase: OnDemandPhase.failed,
          position: Duration.zero,
          seek: false,
          information: null,
        ));
      }
    });
  }
  final WatchOnDemand watch;
  final OnDemandTarget item;
  final bool Function() allowed;
  StreamSubscription<OnDemandProgress>? _subscription;
  @override
  Future<void> close() async {
    _subscription?.cancel();
    watch.stop();
    await super.close();
  }
}

Future<void> showOnDemand(
  BuildContext context,
  WatchOnDemand watch,
  OnDemandTarget item,
  GcVideoSurface surface,
  bool Function() allowed,
) async {
  final player = _OnDemandPlayer(watch, item, allowed);
  try {
    player.add(_Control.play);
    await GcTheatre.open(
      context,
      (close) => BlocBuilder<_OnDemandPlayer, OnDemandProgress>(
        bloc: player,
        builder: (_, progress) {
          final phase = progress.phase;
          final kind = item.episode == null ? 'movie' : 'episode';
          final message = switch (phase) {
            OnDemandPhase.loading => 'Opening $kind…',
            OnDemandPhase.buffering => 'Buffering…',
            OnDemandPhase.failed => 'Couldn’t play this $kind.',
            OnDemandPhase.denied => 'Playback unavailable.',
            OnDemandPhase.ended =>
              item.episode == null ? 'Movie ended.' : 'Episode ended.',
            _ => null,
          };
          return PlaybackOverlay(
            surface: surface,
            exit: close,
            message: message,
            information: progress.information,
            announceEveryTune: false,
            terminal:
                phase == OnDemandPhase.failed ||
                phase == OnDemandPhase.ended ||
                phase == OnDemandPhase.denied,
            controls: (primary) => [
              if (phase == OnDemandPhase.failed || phase == OnDemandPhase.ended)
                GcButton(
                  label: phase == OnDemandPhase.failed ? 'Retry' : 'Replay',
                  focusNode: primary,
                  onPressed: () => player.add(_Control.play),
                ),
              if (message == null) ...[
                GcButton(
                  label: phase == OnDemandPhase.paused ? 'Resume' : 'Pause',
                  focusNode: primary,
                  onPressed: () => player.add(_Control.toggle),
                ),
                if (progress.seek) ...[
                  GcButton(
                    label: 'Back 10 seconds',
                    onPressed: () => player.add(_Control.rewind),
                  ),
                  GcButton(
                    label: 'Forward 10 seconds',
                    onPressed: () => player.add(_Control.forward),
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
  }
}

sealed class _Intent {}

final class _Play extends _Intent {
  _Play(this.id);
  final String id;
}

final class _Retry extends _Intent {}

final class _Stop extends _Intent {}

final class _Update extends _Intent {
  _Update(this.status);
  final LiveStatus status;
}

final class _LiveBloc extends Bloc<_Intent, LiveStatus> {
  _LiveBloc(this.session) : super(session.status) {
    on<_Intent>((intent, emit) {
      switch (intent) {
        case _Play():
          session.tune(LiveChannel(intent.id));
        case _Stop():
          session.stop();
        case _Retry():
          session.retry();
        case _Update():
          if (intent.status == session.status) emit(intent.status);
      }
    });
    _states = session.states.listen((status) => add(_Update(status)));
  }
  final PlaybackSession session;
  late final StreamSubscription<LiveStatus> _states;
  @override
  Future<void> close() async {
    final states = _states.cancel();
    session.stop();
    await Future.wait([states, super.close()]);
  }
}

class LiveBrowser extends StatefulWidget {
  const LiveBrowser({
    super.key,
    required this.session,
    required this.surface,
    required this.back,
    required this.home,
    required this.channels,
    required this.openSettings,
  });
  final PlaybackSession session;
  final GcVideoSurface surface;
  final FocusNode back;
  final Widget home;
  final Widget Function(void Function(String)) channels;
  final void Function() openSettings;

  @override
  State<LiveBrowser> createState() => _LiveState();
}

class _LiveState extends State<LiveBrowser> {
  late final _bloc = _LiveBloc(widget.session);
  final _return = FocusNode();
  final _picture = FocusNode();
  late final StreamSubscription<LiveStatus> _status;

  @override
  void initState() {
    super.initState();
    _status = widget.session.states.listen((status) {
      switch (status) {
        case LiveStatus.idle:
          GcFocus.afterLayout(widget.back);
        case LiveStatus.loading:
          GcFocus.afterLayout(_picture);
        case LiveStatus.rejected || LiveStatus.failed || LiveStatus.blocked:
          GcFocus.afterLayout(_return);
        default:
          break;
      }
    });
  }

  @override
  void dispose() {
    _status.cancel();
    _bloc.close();
    _picture.dispose();
    _return.dispose();
    super.dispose();
  }

  void _play(String id) {
    _bloc.add(_Play(id));
  }

  void _stop() {
    _bloc.add(_Stop());
  }

  @override
  Widget build(BuildContext context) => BlocBuilder<_LiveBloc, LiveStatus>(
    bloc: _bloc,
    builder: (context, status) => status == LiveStatus.idle
        ? GcSectionsList(children: [widget.home, widget.channels(_play)])
        : _player(status),
  );

  Widget _player(LiveStatus status) => GcForm(
    children: [
      if (status == LiveStatus.failed ||
          status == LiveStatus.rejected ||
          status == LiveStatus.blocked)
        GcButton(
          label: 'Back to channels',
          focusNode: _return,
          onPressed: _stop,
        ),
      GcStatus(
        kind: switch (status) {
          LiveStatus.loading || LiveStatus.reconnecting => GcStatusKind.loading,
          LiveStatus.playing || LiveStatus.idle => GcStatusKind.info,
          _ => GcStatusKind.error,
        },
        message: switch (status) {
          LiveStatus.loading => 'Connecting to channel…',
          LiveStatus.playing => 'Playing live',
          LiveStatus.reconnecting => 'Reconnecting…',
          LiveStatus.rejected => 'Login rejected. Check your provider account.',
          LiveStatus.blocked =>
            'Stream refused. Check the connection limit or server settings.',
          LiveStatus.failed => 'Unable to play this channel. Playback requires a connection to your provider.',
          LiveStatus.idle => 'Stopped',
        },
      ),
      if (status == LiveStatus.failed)
        GcButton(label: 'Retry', onPressed: () => _bloc.add(_Retry())),
      if (status == LiveStatus.rejected)
        GcButton(label: 'Account settings', onPressed: widget.openSettings),
      if (status == LiveStatus.playing ||
          status == LiveStatus.reconnecting ||
          status == LiveStatus.loading)
        GcVideoSlot(
          focusNode: _picture,
          surface: widget.surface,
          label: 'Return to channels',
          controls: GcButton(
            label: 'Back to channels',
            onPressed: _stop,
            kind: GcButtonKind.secondary,
          ),
          onPressed: _stop,
        ),
    ],
  );
}
