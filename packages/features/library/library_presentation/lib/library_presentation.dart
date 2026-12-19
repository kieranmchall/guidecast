import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, FocusNode, State, StatefulWidget, ValueKey, Widget;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder;
import 'package:library_application/library_application.dart';
import 'package:library_domain/library_domain.dart';

/// Send an explicit selection to the mounted browser through its ordinary
/// group reducer. The group editor never listens to these requests.
final class GroupNavigation {
  bool Function(String)? _select;
  bool reveal(String group) {
    final select = _select;
    if (select == null) return false;
    return select(group);
  }
}

final class ChannelGroupPicker {
  void Function()? _dismiss;
  Object _generation = Object();

  /// A failed relock may not publish a storage event. Retire both the
  /// visible route and a choice already awaiting delivery to its caller.
  void invalidate({bool disposing = false}) {
    _generation = Object();
    final dismiss = _dismiss;
    _dismiss = null;
    if (dismiss == null) return;
    if (disposing) {
      scheduleMicrotask(dismiss);
    } else {
      dismiss();
    }
  }

  Future<bool> open(
    BuildContext context,
    FindChannelGroup lookup,
    String channel, {
    String? returnGroup,
    required bool Function() current,
    required bool Function(String group, int index) reveal,
  }) async {
    if (_dismiss != null) return false;
    final generation = _generation = Object();
    bool valid() => generation == _generation && context.mounted && current();
    try {
      String? group = returnGroup;
      var offset = FindChannelGroup.first;
      while (group == null && valid()) {
        final (:rows, :single, :more) = lookup.choices(channel, offset);
        if (rows.isEmpty) return false;
        if (single) {
          group = rows.single.id;
          break;
        }
        const step = FindChannelGroup.pageLength;
        late final StreamSubscription<void> updates;
        final choice =
            await GcChoices.pick(
              context,
              title: 'Choose channel group',
              entries: [
                for (final row in rows)
                  (id: 'group/${row.id}', label: row.title),
                if (offset > FindChannelGroup.first)
                  (id: '@previous', label: 'Previous groups'),
                if (more) (id: '@more', label: 'More groups'),
              ],
              onOpen: (dismiss) {
                _dismiss = dismiss;
                updates = lookup.changes.listen(
                  (_) => invalidate(),
                  onDone: invalidate,
                );
              },
            ).whenComplete(() {
              if (generation == _generation) _dismiss = null;
              return updates.cancel();
            });
        switch (choice) {
          case null:
            return false;
          case '@previous':
            offset -= step;
          case '@more':
            offset += step;
          default:
            group = choice.substring('group/'.length);
        }
      }
      if (!valid() || group == null) return false;
      final index = lookup.position(channel, group);
      return index != null && reveal(group, index);
    } on ChannelGroupFailure catch (error) {
      if (!valid()) return false;
      final cause = switch (error.cause) {
        ChannelGroupCause.invalid =>
          'Invalid local record. Refresh the library.',
        ChannelGroupCause.busy => 'Library busy. Try again shortly.',
        ChannelGroupCause.closed => 'Library closed. Reopen Guidecast.',
        ChannelGroupCause.finished => 'Library changed. Try again.',
        ChannelGroupCause.storage =>
          'Cannot read local storage. Try again later.',
        ChannelGroupCause.migration =>
          'Library update failed. Reopen Guidecast.',
        ChannelGroupCause.unknown => 'Try again later.',
      };
      await GcConfirmation.ask(
        context,
        title: switch (error.operation) {
          ChannelGroupOperation.memberships => 'Could not read channel groups',
          ChannelGroupOperation.position => 'Could not locate channel',
          ChannelGroupOperation.sidebar => 'Could not open channel group',
        },
        message: '$cause (${error.code})',
        cancel: 'Close',
      );
      return false;
    }
  }
}

sealed class _Intent {}

final class _Reload extends _Intent {}

final class _Failed extends _Intent {}

final class _Select extends _Intent {
  _Select(this.id);
  final String? id;
}

final class _Reveal extends _Intent {
  _Reveal(this.page);
  final GroupView page;
}

final class _Edit extends _Intent {
  _Edit(this.id, this.action);
  final String id;
  final GroupAction action;
}

final class _Reset extends _Intent {}

typedef _State = ({GroupView? page, bool failed});

final class _Groups extends Bloc<_Intent, _State> {
  _Groups(this.useCase, this.select, {required this.editor})
    : super((page: null, failed: false)) {
    on<_Intent>(
      _handle,
      transformer: (events, mapper) => events.asyncExpand(mapper),
    );
    _updates = useCase.changes.listen((_) {
      if (!_closed) add(_Reload());
    });
    add(_Reload());
  }
  final OrganiseGroups useCase;
  final void Function(String?) select;
  late final StreamSubscription<void> _updates;
  bool _closed = false;
  final bool editor;

  bool reveal(String group) {
    if (_closed || editor || state.page == null) return false;
    try {
      final page = useCase.selectExact(group);
      if (page == null) return false;
      add(_Reveal(page));
      return true;
    } on GroupFailure catch (failure) {
      throw ChannelGroupFailure(ChannelGroupOperation.sidebar, failure.cause);
    }
  }

  void _handle(_Intent event, Emitter<_State> emit) {
    if (_closed) return;
    try {
      switch (event) {
        case _Reveal(:final page):
          select(page.selected);
          emit((page: page, failed: false));
          return;
        case _Failed():
          throw GroupFailure.unavailable;
        case _Reload():
          useCase.setManaging(editor);
        case _Select(:final id):
          useCase.select(id);
        case _Edit(:final id, :final action):
          useCase.edit(id, action);
        case _Reset():
          useCase.reset();
      }
      var page = useCase.read();
      if (page.managing && page.editing == null && page.rows.isNotEmpty) {
        useCase.select(page.rows.first.id);
        page = useCase.read();
      }
      if (state.page == null || state.page?.selected != page.selected)
        select(page.selected);
      emit((page: page, failed: false));
    } on GroupFailure {
      emit((page: state.page, failed: true));
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    if (editor) useCase.setManaging(false);
    await _updates.cancel();
    await super.close();
  }
}

class LibraryGroups extends StatefulWidget {
  const LibraryGroups({
    super.key,
    required this.groups,
    required this.sidebarTitle,
    required this.select,
    required Widget this.child,
    required FocusNode this.back,
    this.navigation,
    this.locked,
    this.unlock,
  }) : protection = null,
       done = null;

  const LibraryGroups.editor({
    super.key,
    required this.groups,
    required this.sidebarTitle,
    required this.select,
    required void Function() this.done,
    this.locked,
    this.protection,
  }) : navigation = null,
       back = null,
       child = null,
       unlock = null;
  final GroupNavigation? navigation;
  final void Function()? done;
  final String sidebarTitle;
  final OrganiseGroups groups;
  final void Function(String?) select;
  final Widget? child;
  final FocusNode? back;
  final bool Function(String)? locked;
  final void Function(String)? unlock;
  final Widget Function(String)? protection;
  @override
  State<LibraryGroups> createState() => _GroupState();
}

class _GroupState extends State<LibraryGroups> implements GcGroupFeed {
  @override
  int get editingIndex => widget.groups.editingIndex;
  @override
  int get selectedIndex => widget.groups.selectedIndex;
  @override
  List<({String id, String label, bool locked, bool hidden})> Function(int, int)
  get rows {
    final read = widget.done != null
        ? widget.groups.editable
        : widget.groups.visible;
    return (offset, limit) {
      if (_bloc.state.failed) return const [];
      try {
        return [
          for (final group in read(offset, limit))
            (
              id: group.id,
              label: group.title,
              hidden: group.hidden,
              locked: widget.locked?.call(group.id) ?? false,
            ),
        ];
      } on GroupFailure {
        _bloc.add(_Failed());
        return const [];
      }
    };
  }

  late final _bloc = _Groups(
    widget.groups,
    (id) => widget.select(id),
    editor: widget.done != null,
  );
  final _done = FocusNode(), _hide = FocusNode();
  bool _select(String group) => mounted && _bloc.reveal(group);
  @override
  void initState() {
    super.initState();
    widget.navigation?._select = _select;
  }

  @override
  void dispose() {
    if (widget.navigation?._select == _select)
      widget.navigation?._select = null;
    _bloc.close();
    _done.dispose();
    _hide.dispose();
    super.dispose();
  }

  Future<void> _reset() async {
    final confirmed = await GcConfirmation.ask(
      context,
      title: 'Reset groups?',
      message: 'Restore all hidden groups and use the current provider order for this section.',
      cancel: 'Cancel',
      confirm: 'Reset groups',
    );
    if (mounted && confirmed) {
      _bloc.add(_Reset());
      GcFocus.afterLayout(_done);
    }
  }

  @override
  Widget build(BuildContext context) => BlocBuilder<_Groups, _State>(
    bloc: _bloc,
    builder: (_, state) {
      final page = state.page;
      final label = widget.sidebarTitle;
      final done = widget.done;
      final failure = state.failed
          ? GcForm(
              children: [
                const GcStatus(
                  kind: GcStatusKind.error,
                  message:
                      'Group settings are unavailable. Check local storage.',
                ),
                GcButton(
                  label: 'Reload groups',
                  autofocus: true,
                  onPressed: () => _bloc.add(_Reload()),
                ),
                if (done != null) GcButton(label: 'Done', onPressed: done),
              ],
            )
          : null;
      if (done == null) {
        return GcGroupsPane(
          title: label,
          selected: page?.selected,
          favouritesGroup: widget.groups.favouritesGroup,
          back: widget.back!,
          groups: this,
          failure: failure,
          select: (id) {
            if (id != null &&
                id != widget.groups.favouritesGroup &&
                (widget.locked?.call(id) ?? false)) {
              // Keep the requested group while the PIN challenge unmounts the browser.
              widget.groups.select(id);
              widget.unlock?.call(id);
              return;
            }
            _bloc.add(_Select(id));
          },
          child: widget.child!,
        );
      }
      if (page == null || failure != null) {
        return GcPage(
          title: 'Manage $label',
          body:
              failure ??
              const GcStatus(
                kind: GcStatusKind.loading,
                message: 'Loading groups…',
              ),
        );
      }
      final editing = page.editing;
      void move(GroupAction action) {
        if (editing == null) return;
        _bloc.add(_Edit(editing.id, action));
        GcFocus.afterLayout(_hide);
      }

      return GcGroupsPane.editor(
        title: 'Manage $label',
        selected: editing?.id,
        groups: this,
        select: (id) => _bloc.add(_Select(id)),
        menuFocus: editing == null ? _done : _hide,
        menu: GcForm(
          // A held press belongs to the exact group and action state it started on.
          key: ValueKey((
            editing?.id,
            editing?.hidden,
            editing == null ? null : widget.locked?.call(editing.id),
          )),
          children: [
            if (editing != null) ...[
              GcStatus(message: 'Editing ${editing.title}'),
              GcButton(
                key: const ValueKey('visibility'),
                label: editing.hidden ? 'Restore group' : 'Hide group',
                focusNode: _hide,
                onPressed: () => move(
                  editing.hidden ? GroupAction.restore : GroupAction.hide,
                ),
              ),
              GcButton(
                key: const ValueKey('up'),
                label: 'Move up',
                kind: GcButtonKind.secondary,
                onPressed: page.canMoveUp ? () => move(GroupAction.up) : null,
              ),
              GcButton(
                key: const ValueKey('down'),
                label: 'Move down',
                kind: GcButtonKind.secondary,
                onPressed: page.canMoveDown
                    ? () => move(GroupAction.down)
                    : null,
              ),
              if (widget.protection != null) widget.protection!(editing.id),
            ],
            if (editing == null)
              const GcStatus(message: 'No groups in this library.'),
            GcButton(label: 'Done', focusNode: _done, onPressed: done),
            GcButton(
              label: 'Reset provider order',
              kind: GcButtonKind.secondary,
              onPressed: _reset,
            ),
          ],
        ),
      );
    },
  );
}

sealed class _FavouriteIntent {}

final class _Observe extends _FavouriteIntent {}

final class _Save extends _FavouriteIntent {
  _Save(this.enabled);
  final bool enabled;
}

enum _Mark { saved, available, blocked, failed }

final class _FavouriteBloc extends Bloc<_FavouriteIntent, _Mark> {
  _FavouriteBloc(this.library, this.item, this.removed)
    : super(_read(library, item)) {
    on<_FavouriteIntent>((event, emit) {
      if (_closed) return;
      if (event case _Save(:final enabled)) {
        try {
          library.setSaved(item, enabled: enabled);
        } on FavouriteFailure {
          emit(_Mark.failed);
          return;
        }
        if (!enabled) removed();
      }
      emit(_read(library, item));
    }, transformer: (events, mapper) => events.asyncExpand(mapper));
    _updates = library.changes.listen((_) {
      if (!_closed) add(_Observe());
    });
  }
  final ManageFavourites library;
  final FavouriteId item;
  final void Function() removed;
  late final StreamSubscription<void> _updates;
  bool _closed = false;
  static _Mark _read(ManageFavourites library, FavouriteId item) {
    try {
      return switch (library.saved(item)) {
        true => _Mark.saved,
        false => _Mark.available,
        null => _Mark.blocked,
      };
    } on FavouriteFailure {
      return _Mark.failed;
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    await _updates.cancel();
    await super.close();
  }
}

/// Key the action by item so a held press cannot follow a replacement row.
class FavouriteAction extends StatefulWidget {
  FavouriteAction({
    required this.library,
    required this.item,
    required this.title,
    required this.onRemoved,
    this.compact = false,
  }) : super(key: ValueKey(item));
  final ManageFavourites library;
  final FavouriteId item;
  final String title;
  final bool compact;
  final void Function() onRemoved;
  @override
  State<FavouriteAction> createState() => _FavouriteState();
}

class _FavouriteState extends State<FavouriteAction> {
  late final _bloc = _FavouriteBloc(
    widget.library,
    widget.item,
    () => widget.onRemoved(),
  );
  @override
  void dispose() {
    _bloc.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BlocBuilder<_FavouriteBloc, _Mark>(
    bloc: _bloc,
    builder: (_, mark) => GcFavourite(
      title: widget.title,
      compact: widget.compact,
      saved: mark == _Mark.saved,
      failed: mark == _Mark.failed,
      onPressed: mark == _Mark.blocked
          ? null
          : () => _bloc.add(
              mark == _Mark.failed ? _Observe() : _Save(mark != _Mark.saved),
            ),
    ),
  );
}

enum _HistoryIntent { watched, unwatched, reload }

sealed class _HistoryState {}

final class _HistoryReady extends _HistoryState {
  _HistoryReady(this.value);
  final ViewingState value;
}

final class _HistoryError extends _HistoryState {
  _HistoryError(this.failure, this.retry);
  final HistoryFailure failure;
  final _HistoryIntent retry;

  String get message {
    final explanation = switch (retry) {
      _HistoryIntent.reload => 'Couldn’t read watch progress.',
      _HistoryIntent.watched => 'Couldn’t mark as watched.',
      _HistoryIntent.unwatched => 'Couldn’t mark as unwatched.',
    };
    return '$explanation (${failure.code})';
  }
}

final class _HistoryBloc extends Bloc<_HistoryIntent, _HistoryState> {
  _HistoryBloc(ManageHistory history, ViewingId id, bool Function() allowed)
    : super(_read(history, id)) {
    on<_HistoryIntent>((intent, emit) {
      if (!allowed()) return;
      if (intent != _HistoryIntent.reload) {
        try {
          history.mark(id, watched: intent == _HistoryIntent.watched);
        } on HistoryFailure catch (failure) {
          emit(_HistoryError(failure, intent));
          return;
        }
      }
      // A failed refresh after a committed edit retries only the read.
      emit(_read(history, id));
    }, transformer: (events, mapper) => events.asyncExpand(mapper));
  }

  static _HistoryState _read(ManageHistory history, ViewingId id) {
    try {
      return _HistoryReady(history.read(id));
    } on HistoryFailure catch (failure) {
      return _HistoryError(failure, _HistoryIntent.reload);
    }
  }
}

class ViewingActions extends StatefulWidget {
  ViewingActions({
    required this.history,
    required this.id,
    required this.focus,
    required this.allowed,
    required this.play,
  }) : super(key: ValueKey(id));
  final ManageHistory history;
  final ViewingId id;
  final FocusNode? focus;
  final bool Function() allowed;
  final void Function(bool restart) play;
  @override
  State<ViewingActions> createState() => _ViewingActionsState();
}

class _ViewingActionsState extends State<ViewingActions> {
  late final _bloc = _HistoryBloc(
    widget.history,
    widget.id,
    () => mounted && widget.allowed(),
  );

  @override
  void dispose() {
    _bloc.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<_HistoryBloc, _HistoryState>(
        bloc: _bloc,
        builder: (_, result) {
          if (result is _HistoryError)
            return GcForm(
              children: [
                GcStatus(message: result.message, kind: GcStatusKind.error),
                GcButton(
                  label: 'Retry progress',
                  autofocus: widget.focus == null,
                  focusNode: widget.focus,
                  onPressed: () => _bloc.add(result.retry),
                ),
              ],
            );
          final state = (result as _HistoryReady).value;
          final position = state.position;
          return GcForm(
            children: [
              GcButton(
                label: position != null
                    ? 'Resume from ${ManageHistory.time(position)}'
                    : widget.id.episode == null
                    ? 'Play'
                    : 'Play episode',
                autofocus: widget.focus == null,
                focusNode: widget.focus,
                onPressed: () => widget.play(state.watched),
              ),
              if (position != null)
                GcButton(
                  label: 'Start over',
                  kind: GcButtonKind.secondary,
                  onPressed: () => widget.play(true),
                ),
              GcButton(
                key: const ValueKey('watched-action'),
                label: state.watched ? 'Mark unwatched' : 'Mark watched',
                kind: GcButtonKind.secondary,
                onPressed: () => _bloc.add(
                  state.watched
                      ? _HistoryIntent.unwatched
                      : _HistoryIntent.watched,
                ),
              ),
            ],
          );
        },
      );
}
