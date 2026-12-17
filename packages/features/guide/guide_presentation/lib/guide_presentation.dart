import 'dart:async';
import 'dart:typed_data';

import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show
        BuildContext,
        StatelessWidget,
        Widget,
        State,
        StatefulWidget,
        FocusNode,
        ValueKey;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder, BlocConsumer;
import 'package:guide_application/guide_application.dart';
import 'package:guide_domain/guide_domain.dart';

part 'src_extra.dart';
part 'src_timeline.dart';

sealed class GuideIntent {}

final class RecalculateListings extends GuideIntent {}

final class CheckGuide extends GuideIntent {}

final class PauseGuide extends GuideIntent {}

final class ReloadGuide extends GuideIntent {}

final class _Tick extends GuideIntent {}

final class _Visible extends GuideIntent {
  _Visible(this.ids);
  final List<String> ids;
}

final class _Progress extends GuideIntent {
  _Progress(this.status);
  final GuideStatus status;
}

typedef GuideState = ({GuideStatus status, Map<String, Programme> current});

final class GuideBloc extends Bloc<GuideIntent, GuideState> {
  GuideBloc(this._refresh, Stream<List<String>> visible)
    : super((
        status: (saved: null, busy: false, error: null),
        current: const {},
      )) {
    on<GuideIntent>(
      _handle,
      transformer: (events, mapper) => events.asyncExpand(mapper),
    );
    _channels = visible.listen((ids) => _send(_Visible(ids)));
    _changes = _refresh.changes.listen((status) => _send(_Progress(status)));
    add(CheckGuide());
  }
  final RefreshGuide _refresh;

  /// A lazily built row can be well beyond the first catalogue window.
  String? localDetail(String id) {
    if (_closed) return null;
    try {
      final show = _refresh.current([id])[id];
      return show == null ? null : '${show.localTime} · ${show.title}';
    } on GuideFailure {
      return null;
    }
  }

  late final StreamSubscription<List<String>> _channels;
  late final StreamSubscription<GuideStatus> _changes;
  Timer? _clock;
  var _ids = const <String>[];
  bool _closed = false;
  void _send(GuideIntent event) {
    if (!_closed) add(event);
  }

  void _handle(GuideIntent event, Emitter<GuideState> emit) {
    if (_closed) return;
    final status = state.status;
    switch (event) {
      case CheckGuide():
        _clock ??= Timer.periodic(
          RefreshGuide.clockStep,
          (_) => _send(_Tick()),
        );
        _refresh.resume();
      case PauseGuide():
        _clock?.cancel();
        _clock = null;
        _refresh.pause();
        return;
      case ReloadGuide():
        _refresh.request(manual: true);
        return;
      case _Progress(:final status):
        _publish(status, emit);
        return;
      case _Visible(:final ids):
        _ids = ids;
      case _Tick() || RecalculateListings():
        break;
    }
    _publish(status, emit);
  }

  void _publish(GuideStatus status, Emitter<GuideState> emit) {
    try {
      emit((status: status, current: _refresh.current(_ids)));
    } on GuideFailure {
      emit((
        status: (saved: status.saved, busy: false, error: GuideFailure.storage),
        current: const {},
      ));
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    _clock?.cancel();
    _refresh.dispose();
    await Future.wait([_channels.cancel(), _changes.cancel()]);
    await super.close();
  }
}

/// The host connects the current page to the schedule without either
/// presentation package depending on the other.
class GuideListings extends StatelessWidget {
  const GuideListings({super.key, required this.bloc, required this.builder});
  final GuideBloc bloc;
  final Widget Function(Map<String, String>, Widget) builder;
  @override
  Widget build(BuildContext context) => BlocBuilder<GuideBloc, GuideState>(
    bloc: bloc,
    builder: (_, state) {
      final status = state.status;
      final local = status.saved
          ?.toLocal()
          .toIso8601String()
          .split('.')
          .first
          .replaceFirst('T', ' ');
      final freshness = local == null
          ? 'No saved guide'
          : 'Guide updated $local · Unzoned times use this device’s time zone.';
      final message = switch (status.error) {
        GuideFailure.denied => 'Check your provider account.',
        GuideFailure.storage => 'Check available storage.',
        GuideFailure.invalid => 'The schedule is incomplete. Try again later.',
        GuideFailure.unavailable => 'Guide unavailable. Check your connection.',
        GuideFailure.cancelled => 'Guide refresh interrupted.',
        null => status.busy ? 'Refreshing guide…' : null,
      };
      return builder(
        {
          for (final entry in state.current.entries)
            entry.key: '${entry.value.localTime} · ${entry.value.title}',
        },
        GcForm(
          children: [
            GcStatus(
              kind: status.error != null
                  ? GcStatusKind.error
                  : status.busy
                  ? GcStatusKind.loading
                  : GcStatusKind.info,
              message: message == null ? freshness : '$message $freshness',
            ),
            GcButton(
              label: 'Refresh guide',
              onPressed: status.error == GuideFailure.denied
                  ? null
                  : () => bloc.add(ReloadGuide()),
            ),
          ],
        ),
      );
    },
  );
}
