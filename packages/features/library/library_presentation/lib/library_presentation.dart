import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, FocusNode, State, StatefulWidget, ValueKey, Widget;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder;
import 'package:library_application/library_application.dart';
import 'package:library_domain/library_domain.dart';

sealed class _Intent {}

final class _Reload extends _Intent {}

final class _Failed extends _Intent {}

final class _Manage extends _Intent {}

final class _Select extends _Intent {
  _Select(this.id);
  final String? id;
}

final class _Edit extends _Intent {
  _Edit(this.id, this.action);
  final String id;
  final GroupAction action;
}

final class _Reset extends _Intent {}

typedef _State = ({GroupView? page, bool failed});

final class _Groups extends Bloc<_Intent, _State> {
  _Groups(this.useCase, this.select) : super((page: null, failed: false)) {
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
  String? _lastEdit;
  void _handle(_Intent event, Emitter<_State> emit) {
    if (_closed) return;
    try {
      switch (event) {
        case _Failed():
          throw GroupFailure.unavailable;
        case _Reload():
          break;
        case _Manage():
          final wasEditing = state.page?.managing ?? false;
          if (wasEditing) _lastEdit = state.page?.editing?.id;
          useCase.manage();
          if (!wasEditing) useCase.select(_lastEdit ?? state.page?.selected);
        case _Select(:final id):
          if (state.page?.managing != true) _lastEdit = null;
          useCase.select(id);
        case _Edit(:final id, :final action):
          useCase.edit(id, action);
        case _Reset():
          _lastEdit = null;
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
    required this.child,
    required this.back,
    this.locked,
    this.unlock,
    this.protection,
  });
  final String sidebarTitle;
  final OrganiseGroups groups;
  final void Function(String?) select;
  final Widget child;
  final FocusNode back;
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
  List<({String id, String label, bool locked, bool hidden})> Function(int, int)
  get rows {
    final read = _bloc.state.page?.managing == true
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

  late final _bloc = _Groups(widget.groups, (id) => widget.select(id));
  final _manage = FocusNode(), _hide = FocusNode();
  @override
  void dispose() {
    _bloc.close();
    _manage.dispose();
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
      GcFocus.afterLayout(_manage);
    }
  }

  @override
  Widget build(BuildContext context) => BlocBuilder<_Groups, _State>(
    bloc: _bloc,
    builder: (_, state) {
      final page = state.page;
      final label = widget.sidebarTitle;
      if (page == null || !page.managing || state.failed) {
        return GcGroupsPane(
          title: label,
          selected: page?.selected,
          back: widget.back,
          groups: this,
          failure: state.failed
              ? GcForm(
                  children: [
                    const GcStatus(
                      kind: GcStatusKind.error,
                      message: 'Group settings are unavailable. Check local storage.',
                    ),
                    GcButton(
                      label: 'Reload groups',
                      onPressed: () => _bloc.add(_Reload()),
                    ),
                  ],
                )
              : null,
          manageFocus: _manage,
          manage: () {
            _bloc.add(_Manage());
          },
          select: (id) {
            if (id != null && (widget.locked?.call(id) ?? false)) {
              // Keep the requested group while the PIN challenge unmounts the browser.
              widget.groups.select(id);
              widget.unlock?.call(id);
              return;
            }
            _bloc.add(_Select(id));
          },
          child: widget.child,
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
        menuFocus: editing == null ? _manage : _hide,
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
            GcButton(
              label: 'Done',
              focusNode: _manage,
              onPressed: () {
                _bloc.add(_Manage());
                GcFocus.afterLayout(_manage);
              },
            ),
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
