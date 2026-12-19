import 'dart:async';

import 'package:library_domain/library_domain.dart';

/// Resolve the destination from fresh access and membership checks. The
/// chooser never retains a row number across a catalogue replacement.
final class FindChannelGroup {
  FindChannelGroup(this._store, this._allowed);
  final ChannelGroupRepository _store;
  final bool Function(String) _allowed;
  static const first = 0, pageLength = 6;
  Stream<void> get changes => _store.changes;

  ({List<Group> rows, bool single, bool more}) choices(
    String channel,
    int offset,
  ) {
    final rows = _allowed(channel)
        ? _store.memberships(channel, offset, pageLength + 1)
        : const <Group>[];
    return (
      rows: rows.take(pageLength).toList(),
      single: offset == first && rows.length == 1,
      more: rows.length > pageLength,
    );
  }

  int? position(String channel, String group) =>
      _allowed(channel) ? _store.position(channel, group) : null;
}

typedef GroupView = ({
  List<Group> rows,
  Group? editing,
  String? selected,
  bool managing,
  bool hasGroups,
  bool previous,
  bool more,
  bool canMoveUp,
  bool canMoveDown,
});

/// Only request a page and one lookahead. Retain the selected group
/// independently of the management cursor and its hidden entries.
final class OrganiseGroups {
  OrganiseGroups(this._store, {this.favouritesGroup});
  final String? favouritesGroup;
  final GroupRepository _store;
  static const _step = 6;
  Stream<void> get changes => _store.changes;
  int _offset = 0, _selectedIndex = 0, _editorIndex = 0;
  String? _selected, _editing;
  bool _managing = false;

  List<Group> visible(int offset, int limit) =>
      _store.read(offset, limit, includeHidden: false);

  int get editingIndex => _editorIndex;
  int get selectedIndex => _selectedIndex;
  List<Group> editable(int offset, int limit) =>
      _store.read(offset, limit, includeHidden: true);

  /// Validate the exact destination on a separate cursor before committing
  /// any selection. A failed page read must leave the original rail intact.
  GroupView? selectExact(String id) {
    if (_managing) return null;
    final next = OrganiseGroups(_store, favouritesGroup: favouritesGroup)
      ..select(id);
    final page = next.read();
    if (page.selected != id) return null;
    _offset = next._offset;
    _selectedIndex = next._selectedIndex;
    _selected = id;
    _editing = null;
    return page;
  }

  void select(String? id) {
    if (_managing) {
      // Favourites is a filter, never a provider group the editor may mutate.
      _editing = id != null && id == favouritesGroup
          ? editable(0, 1).firstOrNull?.id
          : id;
    } else {
      _selected = id;
      _editing = null;
    }
  }

  /// The same library can be opened directly from Settings or remounted
  /// after a PIN challenge. A remount must not toggle mode or lose the cursor.
  void setManaging(bool value) {
    if (_managing == value) return;
    _managing = value;
    if (_managing && _selected != favouritesGroup) _editing ??= _selected;
    _offset = _managing || _selected == null
        ? 0
        : _selectedIndex ~/ _step * _step;
  }

  void page(bool forward) {
    _editing = null;
    _offset = forward
        ? _offset + _step
        : _offset >= _step
        ? _offset - _step
        : 0;
  }

  void edit(String id, GroupAction action) {
    if (_managing && _editing == id) _store.change(id, action);
  }

  void reset() {
    if (!_managing) return;
    _store.reset();
    _offset = 0;
    _editing = null;
    _selected = null;
  }

  // A replacement can drop several pages at once. Find the final
  // surviving neighbour without pulling the complete list into memory.
  String? _lastVisible(int upper) {
    var low = 0;
    String? last;
    while (low < upper) {
      final mid = (low + upper) ~/ 2;
      final row = _store.read(mid, 1, includeHidden: false).firstOrNull;
      if (row == null) {
        upper = mid;
      } else {
        last = row.id;
        low = mid + 1;
      }
    }
    return last;
  }

  GroupView read() {
    final selected = _selected;
    if (selected != null && selected != favouritesGroup) {
      final index = _store.index(selected, includeHidden: false);
      if (index != null) {
        if (!_managing && _selectedIndex ~/ _step == _offset ~/ _step)
          _offset = index ~/ _step * _step;
        _selectedIndex = index;
      } else {
        // Preserve the neighbouring visible selection, even at a page
        // boundary. No fallback to hidden content.
        final start = _selectedIndex == 0 ? 0 : _selectedIndex - 1;
        final around = _store.read(start, 2, includeHidden: false);
        _selected = around.isEmpty && start > 0
            ? _lastVisible(start)
            : neighbour(around, selected, _selectedIndex - start)?.id;
        _selectedIndex = _selected == null
            ? 0
            : _store.index(_selected!, includeHidden: false) ?? 0;
        if (!_managing) _offset = _selectedIndex ~/ _step * _step;
      }
    }
    final editor = _managing ? _editing : null;
    if (editor != null) {
      final at = _store.index(editor, includeHidden: true);
      if (at != null) _editorIndex = at;
      _offset = _editorIndex ~/ _step * _step;
    }
    List<Group> readPage() =>
        _store.read(_offset, _step + 1, includeHidden: _managing);
    var page = readPage();
    if (page.isEmpty && _offset > 0) {
      _offset = (_offset - _step).clamp(0, _offset);
      page = readPage();
      if (page.isEmpty && _offset > 0) {
        _offset = 0;
        page = readPage();
      }
    }
    final rows = List<Group>.unmodifiable(page.take(_step));
    final editing = neighbour(rows, editor, _editorIndex - _offset);
    if (_managing) _editing = editing?.id;
    if (editing != null) _editorIndex = _offset + rows.indexOf(editing);
    return (
      rows: rows,
      editing: editing,
      selected: _selected,
      managing: _managing,
      hasGroups:
          rows.isNotEmpty || _store.read(0, 1, includeHidden: true).isNotEmpty,
      previous: _offset > 0,
      more: page.length > _step,
      canMoveUp: editing != null && _editorIndex > 0,
      canMoveDown: editing != null && _editorIndex < _offset + page.length - 1,
    );
  }
}

/// Writes use the requested state, never a toggle on potentially stale data.
final class ManageFavourites {
  ManageFavourites(this._repository, this._allowed);
  final FavouriteRepository _repository;
  final bool Function(FavouriteId) _allowed;
  Stream<void> get changes => _repository.changes;
  bool? saved(FavouriteId item) =>
      _allowed(item) ? _repository.saved(item) : null;
  void setSaved(FavouriteId item, {required bool enabled}) {
    final previous = saved(item);
    if (previous == null) throw FavouriteFailure.unavailable;
    if (previous != enabled) _repository.setSaved(item, enabled: enabled);
  }
}

/// The host supplies the same clock and repository to details and playback.
final class ManageHistory {
  ManageHistory(this._repository, this._now);
  final HistoryRepository _repository;
  final DateTime Function() _now;

  ViewingState read(ViewingId id) => _repository.read(id).state;
  void mark(ViewingId id, {required bool watched}) =>
      _repository.mark(id, watched ? _now() : null);

  ViewingSession begin(ViewingId id, {required bool restart}) {
    final checkpoint = restart ? null : _repository.read(id);
    return ViewingSession._(
      _repository.begin(id, restart: restart),
      _now,
      checkpoint?.state.position,
      checkpoint?.tracks ?? (audio: null, subtitle: null),
    );
  }

  static String time(Duration offset) {
    String pad(int value) => value.toString().padLeft(2, '0');
    final hours = offset.inHours;
    return [
      if (hours > 0) hours.toString(),
      pad(offset.inMinutes.remainder(60)),
      pad(offset.inSeconds.remainder(60)),
    ].join(':');
  }
}

/// One recorder for one tune. Save observed playback only, never speculative
/// seek targets. A transient disk error leaves the previous checkpoint valid.
final class ViewingSession {
  ViewingSession._(this._writer, this._now, this.resume, this._tracks);
  ViewingTracks _tracks;
  ViewingTracks get tracks => _tracks;
  bool _tracksChanged = false;

  /// A confirmed selection can change while paused at a saved position.
  void rememberTracks(ViewingTracks value) {
    if (_closed || _tracks == value) return;
    _tracks = value;
    _tracksChanged = true;
    flush();
  }

  final Duration? resume;
  final HistoryWriter _writer;
  final DateTime Function() _now;
  static const interval = Duration(seconds: 15);
  static const _watchedFraction = 0.95;
  Timer? _timer;
  Duration? _position, _saved;
  bool _closed = false, _complete = false;
  bool _recorded = false;
  bool _played = false;

  /// A failed open or a zero-position stop must not move Last watched.
  bool get playbackRecorded => _played;

  /// Only this session's successful watched write can authorise progression.
  bool get completionRecorded => _recorded;
  HistoryFailure? _checkpointFailure;
  HistoryFailure? get checkpointFailure => _checkpointFailure;

  void observe(Duration position, Duration? duration) {
    if (_closed || position.isNegative) return;
    _position = position;
    if (duration != null &&
        duration > Duration.zero &&
        position.inMicroseconds >= duration.inMicroseconds * _watchedFraction) {
      _complete = true;
      flush();
      return;
    }
    _timer ??= Timer.periodic(interval, (_) => flush());
  }

  void flush() {
    if (_closed) return;
    final position = _position;
    if (!_complete &&
        (position == null || (position == _saved && !_tracksChanged)))
      return;
    try {
      final active = _writer.save(_complete ? null : position, _now(), _tracks);
      _tracksChanged = false;
      _checkpointFailure = null;
      _recorded = active && _complete;
      if (active) _played = _complete || position != Duration.zero;
      _saved = position;
      if (!active || _complete) _close();
    } on HistoryFailure catch (failure) {
      _checkpointFailure = failure;
      // Retry a dirty checkpoint on the next tick or stop, without
      // interrupting playback or mistaking a storage failure for a denial.
    }
  }

  void finish(bool ended) {
    _complete = _complete || ended;
    flush();
    _close();
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    _writer.close();
  }
}
