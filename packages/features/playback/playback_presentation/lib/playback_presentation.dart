import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, FocusNode, State, StatefulWidget, ValueKey, Widget;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder;
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';

sealed class _Intent {}

final class _Browse extends _Intent {
  _Browse({this.group, this.forward});
  final LiveChoice? group;
  final bool? forward;
}

final class _Refresh extends _Intent {}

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

typedef _View = ({LivePage? page, LiveStatus status});

final class _LiveBloc extends Bloc<_Intent, _View> {
  _LiveBloc(this.session, this.browse)
    : super((page: null, status: LiveStatus.idle)) {
    on<_Intent>((intent, emit) {
      switch (intent) {
        case _Play():
          session.tune(LiveChannel(intent.id));
        case _Stop():
          session.stop();
        case _Retry():
          session.retry();
        case _Update():
          if (intent.status == session.status) {
            emit((page: state.page, status: intent.status));
          }
        case _Refresh() || _Browse():
          final page = state.page;
          final group = intent is _Browse ? intent.group : page?.group;
          try {
            final next = browse(
              group: group,
              current: page?.group?.id == group?.id ? page : null,
              forward: intent is _Browse ? intent.forward : null,
            );
            emit((page: next, status: state.status));
          } catch (_) {
            emit((page: null, status: state.status));
          }
      }
    });
    _states = session.states.listen((status) => add(_Update(status)));
    _changes = browse.changes.listen((_) => add(_Refresh()));
    add(_Refresh());
  }
  final PlaybackSession session;
  final BrowseLive browse;
  late final StreamSubscription<LiveStatus> _states;
  late final StreamSubscription<void> _changes;

  @override
  Future<void> close() async {
    final states = _states.cancel();
    final changes = _changes.cancel();
    session.stop();
    await Future.wait([states, changes, super.close()]);
  }
}

class LiveBrowser extends StatefulWidget {
  const LiveBrowser({
    super.key,
    required this.session,
    required this.browse,
    required this.surface,
    required this.back,
    required this.home,
    required this.allChannels,
    required this.openSettings,
  });
  final PlaybackSession session;
  final BrowseLive browse;
  final GcVideoSurface surface;
  final FocusNode back;
  final Widget home;
  final Widget Function(void Function(String)) allChannels;
  final void Function() openSettings;

  @override
  State<LiveBrowser> createState() => _LiveState();
}

class _LiveState extends State<LiveBrowser> {
  late final _bloc = _LiveBloc(widget.session, widget.browse);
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

  void _browse({LiveChoice? group, bool? forward}) {
    _bloc.add(_Browse(group: group, forward: forward));
    GcFocus.afterLayout(widget.back);
  }

  @override
  Widget build(BuildContext context) => BlocBuilder<_LiveBloc, _View>(
    bloc: _bloc,
    builder: (context, view) {
      final page = view.page;
      final group = page?.group;
      if (view.status != LiveStatus.idle) return _player(view.status);
      return GcSectionsList(
        children: [
          widget.home,
          if (page == null)
            const GcStatus(message: 'Channel groups unavailable.'),
          if (group != null) GcButton(label: 'All groups', onPressed: _browse),
          if (page != null && page.items.isNotEmpty)
            GcShelf(
              key: ValueKey(group?.id),
              title: group?.label ?? 'Channel groups',
              fallback: widget.back,
              children: [
                for (final item in page.items)
                  GcTile(
                    key: ValueKey(item.id),
                    label: item.label,
                    symbol: GcSymbol.live,
                    onPressed: () =>
                        group == null ? _browse(group: item) : _play(item.id),
                  ),
              ],
            ),
          if (page != null && page.items.isEmpty && group != null)
            const GcStatus(message: 'No channels in this group.'),
          if (page != null && page.previous)
            GcButton(
              label: 'Previous choices',
              onPressed: () => _browse(group: group, forward: false),
            ),
          if (page != null && page.more)
            GcButton(
              label: 'More choices',
              onPressed: () => _browse(group: group, forward: true),
            ),
          if (group == null) widget.allChannels(_play),
        ],
      );
    },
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
