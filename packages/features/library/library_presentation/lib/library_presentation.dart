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

final class _Slide extends _Intent {
  _Slide(this.forward);
  final bool forward;
}

final class _Page extends _Intent {
  _Page(this.forward);
  final bool forward;
}

final class _Reset extends _Intent {}

typedef _State = ({GroupView? page, bool failed, bool showControls});

final class _Groups extends Bloc<_Intent, _State> {
  _Groups(this.useCase, this.select)
    : super((page: null, failed: false, showControls: false)) {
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
  void _handle(_Intent event, Emitter<_State> emit) {
    if (_closed) return;
    try {
      switch (event) {
        case _Reload():
          break;
        case _Manage():
          useCase.manage();
        case _Select(:final id):
          useCase.select(id);
        case _Edit(:final id, :final action):
          useCase.edit(id, action);
        case _Slide(:final forward):
          useCase.slide(forward);
        case _Page(:final forward):
          useCase.page(forward);
        case _Reset():
          useCase.reset();
      }
      final page = useCase.read();
      if (state.page == null || state.page?.selected != page.selected)
        select(page.selected);
      emit((
        page: page,
        failed: false,
        showControls: state.showControls || page.hasGroups,
      ));
    } on GroupFailure {
      emit((page: state.page, failed: true, showControls: state.showControls));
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
    required this.select,
    required this.child,
    required this.back,
    this.browse = false,
    this.locked,
    this.unlock,
    this.protection,
  });
  final bool browse;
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

class _GroupState extends State<LibraryGroups> {
  late final _bloc = _Groups(widget.groups, (id) => widget.select(id));
  final _manage = FocusNode(), _hide = FocusNode();
  @override
  void dispose() {
    _bloc.close();
    _manage.dispose();
    _hide.dispose();
    super.dispose();
  }

  void _page(bool forward) {
    _bloc.add(_Page(forward));
    GcFocus.afterLayout(_manage);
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
      if (widget.browse && page != null && !page.managing && !state.failed) {
        return GcBrowsePanes(
          before: page.previous ? () => _bloc.add(_Slide(false)) : null,
          after: page.more ? () => _bloc.add(_Slide(true)) : null,
          all: GcButton(
            label: 'All visible',
            selected: page.selected == null,
            kind: GcButtonKind.secondary,
            onPressed: () => _bloc.add(_Select(null)),
          ),
          groups: [
            for (final row in page.rows)
              GcButton(
                label: row.title,
                selected: page.selected == row.id,
                locked: widget.locked?.call(row.id) ?? false,
                kind: GcButtonKind.secondary,
                onPressed: () {
                  _bloc.add(_Select(row.id));
                  if (widget.locked?.call(row.id) ?? false)
                    widget.unlock?.call(row.id);
                },
              ),
          ],
          manage: page.hasGroups
              ? GcButton(
                  label: 'Manage groups',
                  kind: GcButtonKind.secondary,
                  focusNode: _manage,
                  onPressed: () {
                    _bloc.add(_Manage());
                    GcFocus.afterLayout(_manage);
                  },
                )
              : null,
          content: widget.child,
        );
      }
      Widget wrap(Widget child) => widget.browse
          ? GcBrowsePanes(
              groups: const [],
              content: child,
              before: null,
              after: null,
            )
          : child;
      if (state.failed)
        return wrap(
          GcSectionsList(
            children: [
              const GcStatus(
                kind: GcStatusKind.error,
                message: 'Group settings are unavailable. Check local storage.',
              ),
              GcButton(
                label: 'Reload groups',
                onPressed: () => _bloc.add(_Reload()),
              ),
              widget.child,
            ],
          ),
        );
      if (page == null) return wrap(widget.child);
      // Keep the current shelf mounted through a replacement so that
      // removing its last group still has a visible focus destination.
      if (!state.showControls) return widget.child;
      final editing = page.editing;
      void move(GroupAction action) {
        if (editing == null) return;
        _bloc.add(_Edit(editing.id, action));
        GcFocus.afterLayout(_hide);
      }

      return wrap(
        GcSectionsList(
          children: [
            GcShelf(
              key: const ValueKey('groups'),
              selectedKey: page.managing
                  ? (editing == null ? null : ValueKey((group: editing.id)))
                  : (page.selected == null
                        ? const ValueKey('all')
                        : ValueKey((group: page.selected!))),
              title: page.managing ? 'Choose a group to edit' : 'Groups',
              fallback: page.hasGroups ? _manage : widget.back,
              children: [
                if (!page.managing)
                  GcButton(
                    key: const ValueKey('all'),
                    label: 'All visible',
                    selected: page.selected == null,
                    kind: GcButtonKind.secondary,
                    onPressed: () => _bloc.add(_Select(null)),
                  ),
                for (final row in page.rows)
                  GcButton(
                    key: ValueKey((group: row.id)),
                    locked: widget.locked?.call(row.id) ?? false,
                    label: row.hidden ? '${row.title} · Hidden' : row.title,
                    kind: GcButtonKind.secondary,
                    selected:
                        row.id == (page.managing ? editing?.id : page.selected),
                    onPressed: () {
                      _bloc.add(_Select(row.id));
                      if (!page.managing &&
                          (widget.locked?.call(row.id) ?? false))
                        widget.unlock?.call(row.id);
                      if (page.managing) GcFocus.afterLayout(_hide);
                    },
                  ),
              ],
            ),
            if (editing != null)
              GcShelf(
                key: const ValueKey('actions'),
                title: editing.title,
                fallback: _manage,
                children: [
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
                    onPressed: page.canMoveUp
                        ? () => move(GroupAction.up)
                        : null,
                  ),
                  GcButton(
                    key: const ValueKey('down'),
                    label: 'Move down',
                    kind: GcButtonKind.secondary,
                    onPressed: page.canMoveDown
                        ? () => move(GroupAction.down)
                        : null,
                  ),
                ],
              ),
            GcForm(
              children: [
                if (editing != null && widget.protection != null)
                  widget.protection!(editing.id),
                if (page.previous)
                  GcButton(
                    label: 'Previous groups',
                    onPressed: () => _page(false),
                  ),
                if (page.more)
                  GcButton(label: 'More groups', onPressed: () => _page(true)),
                if (page.hasGroups || page.managing)
                  GcButton(
                    label: page.managing ? 'Done' : 'Manage groups',
                    focusNode: _manage,
                    onPressed: () {
                      _bloc.add(_Manage());
                      GcFocus.afterLayout(_manage);
                    },
                  ),
                if (page.managing)
                  GcButton(
                    label: 'Reset provider order',
                    kind: GcButtonKind.secondary,
                    onPressed: _reset,
                  ),
              ],
            ),
            if (!page.managing) widget.child,
          ],
        ),
      );
    },
  );
}
