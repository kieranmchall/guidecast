import 'dart:async';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_application/library_application.dart';
import 'package:library_domain/library_domain.dart';
import 'package:library_presentation/library_presentation.dart';

class _Store implements ChannelGroupRepository {
  ChannelGroupFailure? failure;
  final updates = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => updates.stream;

  @override
  List<Group> memberships(String channel, int offset, int limit) {
    if (failure?.operation == ChannelGroupOperation.memberships) throw failure!;
    return [
      (id: '@more', title: 'Coast', hidden: false),
      (id: '2', title: 'Port', hidden: false),
    ];
  }

  @override
  int? position(String channel, String group) {
    if (failure?.operation == ChannelGroupOperation.position) throw failure!;
    return group == '@more' ? 42 : null;
  }
}

void main() {
  testWidgets('failed lookup is safe to retry and rechecks access at Select', (
    tester,
  ) async {
    final store = _Store();
    addTearDown(store.updates.close);
    var allowed = true;
    final lookup = FindChannelGroup(store, (_) => allowed);
    await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Guide')));
    final context = tester.element(find.byType(GcStatus));
    final visits = <(String, int)>[];
    final picker = ChannelGroupPicker();
    Future<bool> open() => picker.open(
      context,
      lookup,
      'private-marker',
      current: () => true,
      reveal: (id, index) {
        visits.add((id, index));
        return true;
      },
    );
    Future<void> select() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
    }

    for (final (stage, cause, guidance) in [
      (
        ChannelGroupOperation.memberships,
        ChannelGroupCause.busy,
        'Library busy. Try again shortly. (CG102)',
      ),
      (
        ChannelGroupOperation.position,
        ChannelGroupCause.unknown,
        'Try again later. (CG200)',
      ),
    ]) {
      store.failure = ChannelGroupFailure(stage, cause);
      final result = open();
      await tester.pumpAndSettle();
      if (stage == ChannelGroupOperation.position) await select();
      expect(find.text(guidance), findsOneWidget);
      expect(find.textContaining('private-marker'), findsNothing);
      await select();
      expect(await result, isFalse);
    }
    store.failure = null;
    final blocked = open();
    await tester.pumpAndSettle();
    allowed = false;
    await select();
    expect(await blocked, isFalse);
    expect(visits, isEmpty);
    allowed = true;
    final retried = open();
    await tester.pumpAndSettle();
    await select();
    expect(await retried, isTrue);
    expect(visits, [('@more', 42)]);
    expect(store.updates.hasListener, isFalse);
  });
}
