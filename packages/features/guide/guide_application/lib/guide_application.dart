import 'dart:async';

import 'package:guide_domain/guide_domain.dart';

typedef GuideStatus = ({DateTime? saved, bool busy, GuideFailure? error});

/// A single scheduler per signed-in library. Resume checks actual elapsed UTC
/// time, even if timers were suspended or a daylight-saving boundary passed.
final class RefreshGuide {
  RefreshGuide(this._repository, {DateTime Function() now = DateTime.now})
    : _now = now;
  final GuideRepository _repository;
  final DateTime Function() _now;
  final _changes = StreamController<GuideStatus>.broadcast();
  Stream<GuideStatus> get changes => _changes.stream;
  static const clockStep = Duration(minutes: 1);
  static const _day = Duration(days: 1);
  Timer? _timer;
  bool _busy = false, _active = true, _disposed = false, _denied = false;

  List<Programme> window(String id, DateTime from, DateTime until) {
    try {
      return _repository.read(id, from, until);
    } on GuideFailure {
      return const [];
    }
  }

  Map<String, Programme> current(Iterable<String> ids) {
    final moment = _now().toUtc();
    final end = moment.add(const Duration(microseconds: 1));
    return Map.unmodifiable({
      for (final id in ids)
        if (_repository.read(id, moment, end).firstOrNull
            case final Programme row)
          id: row,
    });
  }

  void pause() {
    _active = false;
    _timer?.cancel();
  }

  void resume() {
    _active = true;
    request();
  }

  void _schedule(Duration delay) {
    if (_active && !_disposed && !_denied) _timer = Timer(delay, request);
  }

  Future<void> request({bool manual = false}) async {
    if (_busy || _disposed || _denied || !_active) return;
    _timer?.cancel();
    _busy = true;
    DateTime? saved;
    GuideFailure? error;
    Duration delay = _day;
    try {
      saved = _repository.lastSuccess;
      final remaining = saved?.add(_day).difference(_now().toUtc());
      if (!manual &&
          remaining != null &&
          remaining > Duration.zero &&
          remaining <= _day) {
        delay = remaining;
      } else {
        _changes.add((saved: saved, busy: true, error: null));
        await _repository.refresh();
        if (!_disposed) saved = _repository.lastSuccess;
      }
    } on GuideFailure catch (failure) {
      error = failure;
      _denied = failure == GuideFailure.denied;
    } catch (_) {
      error = GuideFailure.storage;
    } finally {
      _busy = false;
      if (!_disposed) {
        _changes.add((saved: saved, busy: false, error: error));
        _schedule(delay);
      }
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _repository.cancel();
    _changes.close();
  }
}

enum ExtraAction { save, refresh, remove }

final class ManageExtraGuide {
  ManageExtraGuide(this._repository);
  final ExtraGuideRepository _repository;
  DateTime? get saved => _repository.saved;
  Future<void> run(ExtraAction action, {String? input}) async {
    switch (action) {
      case ExtraAction.save:
        if (input == null || input.trim().isEmpty) throw GuideFailure.invalid;
        await _repository.replace(input);
      case ExtraAction.refresh:
        await _repository.refresh();
      case ExtraAction.remove:
        await _repository.remove();
    }
  }

  void dispose() => _repository.cancel();
}
