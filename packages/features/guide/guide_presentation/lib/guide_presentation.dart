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
part 'src_corrections.dart';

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

typedef GuideState = ({
  GuideStatus status,
  Map<String, Programme> current,
  GuideFailure? readFailure,
});

final class GuideBloc extends Bloc<GuideIntent, GuideState> {
  GuideBloc(this._refresh, Stream<List<String>> visible)
    : super((status: _refresh.status, current: const {}, readFailure: null)) {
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
    final status = _refresh.status;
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
      emit((
        status: status,
        current: _refresh.current(_ids),
        readFailure: null,
      ));
    } catch (error) {
      // A local projection must never overwrite the scheduler or start a
      // download. Re-read on the next clock, visibility or publication event.
      emit((
        status: status,
        readFailure: _readFailure(error),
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

GuideFailure _readFailure(Object error) => switch (error) {
  GuideFailure.readBusy ||
  GuideFailure.readInvalid ||
  GuideFailure.readClosed => error as GuideFailure,
  _ => GuideFailure.read,
};

String _explain(GuideFailure failure) {
  final message = switch (failure) {
    GuideFailure.commitFull => 'Guide save failed. Free disk space.',
    GuideFailure.commitBusy => 'Guide save blocked. Database busy.',
    GuideFailure.read => 'Cannot read saved listings. Reopen the guide.',
    GuideFailure.timeout => 'Guide download timed out. Check connection.',
    GuideFailure.denied => 'Guide access denied. Check your account.',
    GuideFailure.invalid => 'Invalid guide data. Check with provider.',
    GuideFailure.stageFull => 'Guide staging failed. Free disk space.',
    GuideFailure.stageBusy => 'Guide staging blocked. Database busy.',
    GuideFailure.stage => 'Cannot stage listings. Try again later.',
    GuideFailure.commit => 'Cannot save listings. Try again later.',
    GuideFailure.unavailable => 'Guide unavailable. Check connection.',
    GuideFailure.outage => 'Guide service unavailable. Try later.',
    GuideFailure.limited => 'Guide request limit reached. Wait to retry.',
    GuideFailure.interrupted => 'Guide download stopped. Check connection.',
    GuideFailure.refused => 'Guide request blocked. Check provider settings.',
    GuideFailure.tls => 'Guide connection insecure. Contact provider.',
    GuideFailure.response => 'Unexpected guide response. Check with provider.',
    GuideFailure.download => 'Guide download failed. Try again later.',
    GuideFailure.parsing => 'Cannot parse listings. Try again later.',
    GuideFailure.timestamp => 'Invalid guide times. Contact provider.',
    GuideFailure.limit => 'Guide data exceeds limits. Contact provider.',
    GuideFailure.credentials => 'Cannot load guide login. Check account.',
    GuideFailure.cancelled =>
      'Guide refresh cancelled. Reopen the app to resume.',
    GuideFailure.refresh => 'Cannot refresh guide. Try again later.',
    GuideFailure.readBusy => 'Listings busy. Reopen the guide shortly.',
    GuideFailure.readInvalid => 'Saved listings invalid. Check for updates.',
    GuideFailure.loginMissing => 'Guide login missing. Sign in again.',
    GuideFailure.loginDenied => 'Allow secure storage access for guide login.',
    GuideFailure.loginInvalid => 'Invalid guide login settings. Check account.',
    GuideFailure.loginCleanup => 'Finish account recovery to load guide.',
    GuideFailure.loginUnavailable => 'Unlock secure storage to load guide.',
    GuideFailure.storage => 'Cannot update saved guide. Try again later.',
    GuideFailure.stageInvalid => 'Invalid listing batch. Contact provider.',
    GuideFailure.readClosed => 'Listings database closed. Reopen app.',
    GuideFailure.stageClosed => 'Guide staging closed. Reopen app.',
    GuideFailure.commitClosed => 'Guide save closed. Reopen app.',
    GuideFailure.serviceClosed => 'Guide connection closed. Reopen app.',
    GuideFailure.loginClosed => 'Guide login store closed. Reopen app.',
    GuideFailure.redirectWait => 'Guide provider requested a delay.',
  };
  return '${failure.code} · $message';
}

typedef GuideNotice = ({String text, void Function()? retry});

/// The host connects the current page to the schedule without either
/// presentation package depending on the other.
class GuideListings extends StatelessWidget {
  const GuideListings({super.key, required this.bloc, required this.builder});
  final GuideBloc bloc;
  final Widget Function(GuideNotice? notice) builder;
  @override
  Widget build(BuildContext context) => BlocBuilder<GuideBloc, GuideState>(
    bloc: bloc,
    builder: (_, state) {
      final status = state.status;
      final failure = status.error ?? state.readFailure;
      if (failure == null) {
        return builder(
          status.busy ? (text: 'Refreshing guide…', retry: null) : null,
        );
      }
      final pending = status.retryAt;
      final manual = status.manualAfter;
      final next = pending != null
          ? ' Retry at ${guideRetryTime(pending)}.'
          : manual != null
          ? ' Retry after ${guideRetryTime(manual)}.'
          : '';
      final projection = status.error == null;
      return builder((
        text: '${_explain(failure)}$next',
        retry: failure.blocked || next.isNotEmpty || projection
            ? null
            : () => bloc.add(ReloadGuide()),
      ));
    },
  );
}
