import 'package:library_domain/library_domain.dart';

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
  OrganiseGroups(this._store);
  final GroupRepository _store;
  static const _step = 6;
  Stream<void> get changes => _store.changes;
  int _offset = 0, _selectedIndex = 0, _editorIndex = 0;
  String? _selected, _editing;
  bool _managing = false;

  void select(String? id) {
    if (_managing) {
      _editing = id;
    } else {
      _selected = id;
    }
  }

  void manage() {
    _managing = !_managing;
    _editing = null;
    _offset = 0;
    if (!_managing && _selected != null)
      _offset = _selectedIndex ~/ _step * _step;
  }

  void slide(bool forward) {
    if (_managing) return;
    if (forward) {
      if (_store.read(_offset + _step, 1, includeHidden: false).isNotEmpty)
        _offset++;
    } else if (_offset > 0) {
      _offset--;
    }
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
    if (selected != null) {
      final index = _store.index(selected, includeHidden: false);
      if (index != null) {
        if (!_managing &&
            index != _selectedIndex &&
            _selectedIndex ~/ _step == _offset ~/ _step)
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
    final editor = _editing;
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
    _editing = editing?.id;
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
