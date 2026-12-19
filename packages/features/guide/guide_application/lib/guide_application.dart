import 'dart:async';

import 'package:guide_domain/guide_domain.dart';

typedef GuideStatus = ({
  DateTime? saved,
  bool busy,
  GuideFailure? error,
  DateTime? retryAt,
  DateTime? manualAfter,
});

String guideRetryTime(DateTime value) {
  final local = value.toLocal();
  return local.toIso8601String().substring(0, 16).replaceFirst('T', ' ');
}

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
  static const _backoff = [
    Duration(minutes: 1),
    Duration(minutes: 5),
    Duration(minutes: 15),
  ];
  bool _busy = false, _active = true, _disposed = false;
  int _retries = 0;
  DateTime? _saved, _retryAt, _serverMinimum;
  GuideFailure? _error;

  GuideStatus get status => (
    saved: _saved,
    busy: _busy,
    error: _error,
    retryAt: _retryAt,
    manualAfter: _retryAt == null ? _serverMinimum : null,
  );

  ({Programme? now, Programme? next}) nowNext(String id) {
    final from = _now().toUtc(), until = from.add(_day);
    final slots = scheduleSlots(from, until, _repository.read(id, from, until));
    return (
      now: slots.first.show,
      next: slots
          .skip(1)
          .map((slot) => slot.show)
          .whereType<Programme>()
          .firstOrNull,
    );
  }

  Map<String, Programme> current(Iterable<String> ids) {
    final moment = _now().toUtc();
    final end = moment.add(const Duration(microseconds: 1));
    return Map.unmodifiable({
      for (final id in ids)
        if (scheduleSlots(
              moment,
              end,
              _repository.read(id, moment, end),
            ).single.show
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
    if (!_active || _disposed) return;
    // Wake at least once a day even for unusually long server deadlines.
    _timer = Timer(delay > _day ? _day : delay, request);
  }

  Future<void> request({bool manual = false}) async {
    if (_busy || _disposed || !_active || _error?.blocked == true) return;
    _timer?.cancel();
    final now = _now().toUtc();
    final minimum = _serverMinimum;
    if (minimum != null && minimum.isAfter(now)) {
      _schedule((_retryAt ?? minimum).difference(now));
      return;
    }
    _serverMinimum = null;
    final retry = _retryAt;
    if (manual) {
      _retries = 0;
    } else if (retry != null) {
      if (retry.isAfter(now)) {
        _schedule(retry.difference(now));
        return;
      }
    } else if (_error != null) {
      // Resume cannot reset the retry budget, bypass a permanent failure or
      // silently repeat a cancelled operation. Release a delayed manual action.
      if (minimum != null) _changes.add(status);
      return;
    }

    // A manual retry after a failed timestamp read should recheck freshness,
    // not force another download of a snapshot that may already be current.
    final readOnly =
        _error == GuideFailure.read ||
        _error == GuideFailure.readBusy ||
        _error == GuideFailure.readInvalid ||
        _error == GuideFailure.readClosed;
    _retryAt = null;
    _busy = true;
    _error = null;
    var reading = true;
    Duration? delay;
    try {
      _saved = _repository.lastSuccess;
      final remaining = _saved?.add(_day).difference(now);
      if ((!manual || readOnly) &&
          retry == null &&
          remaining != null &&
          remaining > Duration.zero &&
          remaining <= _day) {
        delay = remaining;
      } else {
        _changes.add(status);
        reading = false;
        await _repository.refresh();
        if (_disposed) return;
        reading = true;
        _saved = _repository.lastSuccess;
        delay = _day;
      }
      _retries = 0;
    } catch (error) {
      if (_disposed) return;
      final failedAt = _now().toUtc();
      if (error is GuideRetryAfter && error.until.isAfter(failedAt)) {
        _serverMinimum = error.until;
      }
      _error = switch (error) {
        GuideRetryAfter(:final failure) => failure,
        GuideFailure() => error,
        _ => reading ? GuideFailure.read : GuideFailure.refresh,
      };
      if (!reading && _error!.transient && _retries < _backoff.length) {
        final next = failedAt.add(_backoff[_retries++]);
        final minimum = _serverMinimum;
        _retryAt = minimum != null && minimum.isAfter(next) ? minimum : next;
      }
      delay = (_retryAt ?? _serverMinimum)?.difference(failedAt);
    } finally {
      _busy = false;
      if (!_disposed) {
        _changes.add(status);
        if (delay != null) _schedule(delay);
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

enum GuideDirection { earlier, later, up, down, now }

final class ScheduleView {
  const ScheduleView(
    this.channels,
    this.channel,
    this.anchor,
    this.from,
    this.until,
    this.now,
    this.above,
    this.below,
  );
  final List<GuideChannel> channels;
  final String? channel;
  final DateTime anchor, from, until, now;
  final bool above, below;
  GuideChannel? get current =>
      channels.where((row) => row.id == channel).firstOrNull;
  GuideSlot? _slotAt(DateTime instant) =>
      current?.slots.where((slot) => slot.contains(instant)).firstOrNull;
  GuideSlot? get selected => _slotAt(anchor);
  bool get live => selected?.contains(now) == true;
  String get date => anchor.toLocal().toIso8601String().split('T').first;
}

/// The anchor is an instant, not a column index. Vertical movement never
/// rounds to another row's start. Rows are read in bounded windows.
final class WatchGuideWindow {
  WatchGuideWindow(this.source, {DateTime Function() now = DateTime.now})
    : _clock = now;
  final ScheduleSource source;
  final DateTime Function() _clock;
  int _visibleRows = 4;
  int get visibleRows => _visibleRows;
  void resize(int count, ScheduleView? view) {
    if (count < 1 || count >= 200) throw GuideFailure.invalid;
    final selected =
        view?.channels.indexWhere((row) => row.id == _channel) ?? -1;
    if (selected >= count) _offset += selected - count + 1;
    _visibleRows = count;
  }

  static const _halfHour = Duration(minutes: 30);
  static const _range = Duration(hours: 2);
  static const _epsilon = Duration(microseconds: 1);
  int _offset = 0;
  int? _initialIndex;
  String? _group, _channel;
  DateTime? _anchor, _from;
  final _groups = StreamController<void>.broadcast();
  Stream<void> get groupChanges => _groups.stream;
  String? get selectedChannel => _channel;

  /// Publish one complete destination, including when the playing channel
  /// is in the same group but the guide was browsing another row.
  void revealInGroup(String group, String id, int index, DateTime now) {
    _group = group;
    startAt(id, now, index: index);
    source.cancelLogos();
    _groups.add(null);
  }

  void selectGroup(String? group) {
    if (group == _group) return;
    _group = group;
    _initialIndex = null;
    _offset = 0;
    _channel = null;
    source.cancelLogos();
    _groups.add(null);
  }

  void dispose() {
    source.cancelLogos();
    _groups.close();
  }

  DateTime _floor(DateTime stamp) => DateTime.utc(
    stamp.year,
    stamp.month,
    stamp.day,
    stamp.hour,
    stamp.minute ~/ _halfHour.inMinutes * _halfHour.inMinutes,
  );

  /// Start each explicit visit at the current time without losing the
  /// selected channel, group or vertical position.
  void returnToNow() {
    _from = null;
    _anchor = null;
  }

  ScheduleView read() => _read(_clock().toUtc());

  ScheduleView _read(DateTime now) {
    // The viewport may have resized since the shortcut was chosen.
    // Include neighbours on both sides without reading the entire group.
    if (_initialIndex case final index?) {
      _initialIndex = null;
      final before = (visibleRows - 1) ~/ 2;
      _offset = index > before ? index - before : 0;
    }
    final anchor = _anchor ??= now;
    if (_from == null ||
        anchor.isBefore(_from!) ||
        !anchor.isBefore(_from!.add(_range))) {
      _from = _floor(anchor).subtract(_halfHour);
    }
    final from = _from!, until = from.add(_range);
    List<GuideChannel> fetch() =>
        source.readWindow(_group, _offset, visibleRows + 1, from, until);
    var rows = fetch();
    if (rows.isNotEmpty && rows.length < visibleRows && _offset > 0) {
      _offset = (_offset - (visibleRows - rows.length)).clamp(0, _offset);
      rows = fetch();
    }
    if (rows.isEmpty && _offset > 0) {
      _offset = 0;
      rows = fetch();
    }
    final visible = List<GuideChannel>.unmodifiable(rows.take(visibleRows));
    if (!visible.any((row) => row.id == _channel))
      _channel = visible.firstOrNull?.id;
    return ScheduleView(
      visible,
      _channel,
      anchor,
      from,
      until,
      now,
      _offset > 0,
      rows.length > visibleRows,
    );
  }

  /// Set an initial destination before the first protected read. Keep the
  /// actual read in the schedule reducer, including its normal failure path.
  void startAt(String id, DateTime at, {int? index}) {
    _initialIndex = index;
    _channel = id;
    _anchor = at.toUtc();
    _from = null;
  }

  ScheduleView point(String id, DateTime at) {
    _channel = id;
    _anchor = at.toUtc();
    return read();
  }

  /// The host must be able to decline platform Back synchronously when
  /// the group selector is unavailable.
  bool canStepBack(ScheduleView view) =>
      view.selected?.from.isAfter(_clock().toUtc()) == true;

  /// A short press walks back to the live interval. A null result hands
  /// focus back to the group without changing the selection or window.
  ScheduleView? stepBack(ScheduleView view) {
    final now = _clock().toUtc();
    final selected = view.selected;
    if (selected == null || !selected.from.isAfter(now)) return null;

    final edge = _visibleStart(view, selected, now);
    final earlier = edge.isAfter(now) ? edge.subtract(_epsilon) : now;
    _anchor = earlier;
    final window = earlier.isBefore(view.from) ? _read(now) : view;
    final previous = window._slotAt(earlier);
    if (previous != null &&
        (previous.contains(now) ||
            previous.show?.start.isAfter(now) == false &&
                !_visibleStart(window, previous, now).isAfter(now))) {
      _anchor = now;
    }
    return window.anchor == _anchor ? window : _read(now);
  }

  /// A show can resume after another show interrupts it. Only contiguous
  /// resolved slots prove that it stayed visible across a window boundary.
  /// Limit extra reads for very long broadcasts. A later press can continue
  /// from the last verified boundary without skipping an unknown interval.
  DateTime _visibleStart(ScheduleView view, GuideSlot slot, DateTime now) {
    final show = slot.show;
    var edge = slot.from;
    if (show == null || edge != view.from) return edge;
    const maxWindows = 2;
    for (
      var i = 0;
      i < maxWindows && edge.isAfter(now) && edge.isAfter(show.start);
      i++
    ) {
      final from = edge.subtract(_range);
      final rows = source.readWindow(
        _group,
        _offset,
        visibleRows + 1,
        from,
        edge,
      );
      final row = rows.where((row) => row.id == view.channel).firstOrNull;
      final prior = row?.slots.lastOrNull;
      final programme = prior?.show;
      if (prior == null ||
          prior.until != edge ||
          programme == null ||
          programme.start != show.start ||
          programme.stop != show.stop ||
          programme.title != show.title)
        break;
      edge = prior.from;
      if (edge != from) break;
    }
    return edge;
  }

  /// Only held Back needs a listing boundary. A wheel or trackpad can
  /// scroll back across an empty window after scrolling into the future.
  bool canMoveEarlier(ScheduleView view) {
    final row = view.current;
    final selected = view.selected;
    if (row == null || selected == null) return false;
    return row.slots.any(
          (slot) => slot.show != null && slot.from.isBefore(selected.from),
        ) ||
        source.hasEarlier(row.id, selected.from);
  }

  ScheduleView move(ScheduleView view, GuideDirection direction) {
    if (direction == GuideDirection.now) {
      returnToNow();
      return read();
    }
    final selected = view.selected;
    if (selected == null) return read();
    switch (direction) {
      case GuideDirection.up || GuideDirection.down:
        final down = direction == GuideDirection.down;
        final index =
            view.channels.indexWhere((row) => row.id == view.channel) +
            (down ? 1 : -1);
        if (index >= 0 && index < view.channels.length) {
          _channel = view.channels[index].id;
        } else if (down ? view.below : view.above) {
          _offset += down ? 1 : -1;
          final page = read();
          _channel = down
              ? page.channels.lastOrNull?.id
              : page.channels.firstOrNull?.id;
          return ScheduleView(
            page.channels,
            _channel,
            page.anchor,
            page.from,
            page.until,
            page.now,
            page.above,
            page.below,
          );
        }
      case GuideDirection.earlier:
        _anchor = selected.from.subtract(_epsilon);
      case GuideDirection.later:
        _anchor = selected.until;
      case GuideDirection.now:
        break;
    }
    return read();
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

final class CorrectSchedule {
  CorrectSchedule(this._repo, this._changed);
  final CorrectionRepository _repo;
  final void Function() _changed;
  ScheduleCorrection read(String live) => _repo.settings(live);
  List<MatchPreview> search(
    String live,
    String query,
    int offset,
    DateTime at,
  ) => _repo.search(live, query.trim(), offset, at);
  void save(
    String live,
    Station? manual, {
    String provider = '',
    String extra = '',
    String channel = '',
  }) {
    final current = read(live);
    int parse(String value, int saved) {
      if (value.trim().isEmpty) return saved;
      final minutes = int.tryParse(value.trim(), radix: 10);
      if (minutes == null || minutes.abs() > 1440) throw GuideFailure.invalid;
      return minutes;
    }

    _repo.save(
      live,
      manual,
      parse(provider, current.provider),
      parse(extra, current.extra),
      parse(channel, current.channel),
    );
    _changed();
  }
}

String signedMinutes(int n) => n > 0 ? '+$n' : '$n';
