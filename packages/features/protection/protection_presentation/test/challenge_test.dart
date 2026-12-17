import 'dart:async';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:protection_application/protection_application.dart';
import 'package:protection_domain/protection_domain.dart';
import 'package:protection_presentation/protection_presentation.dart';

class _Pending implements ProtectionStore {
  final result = Completer<bool>();
  @override
  Future<bool> configured() async => true;
  @override
  Attempts get attempts => (failures: 0, retryAfter: null);
  @override
  Future<bool> matches(String pin) => result.future;
  @override
  void record(Attempts attempts) {}
  @override
  void relock() {}
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected operation');
}

void main() {
  testWidgets(
    'changing the PIN removes inputs during verification and handles Back safely',
    (tester) async {
      final store = _Pending();
      final policy = ManageProtection(store, stop: () {});
      final bloc = ProtectionBloc(policy);
      final projections = <String>[];
      final subscription = bloc.stream.listen(
        (value) => projections.add(value.toString()),
      );
      addTearDown(() async {
        await subscription.cancel();
        policy.close();
        await bloc.close();
      });
      await tester.pumpWidget(
        GcApp(
          home: ProtectionGate(
            bloc: bloc,
            reset: () => fail('unexpected reset'),
            builder: (challenge) =>
                challenge ??
                const GcPage(
                  title: 'Settings',
                  body: GcStatus(message: 'Ready'),
                ),
          ),
        ),
      );
      bloc.ask(Action.changePin);
      await tester.pumpAndSettle();
      final inputs = find.byType(GcPasswordField);
      expect(inputs, findsNWidgets(3));
      for (var i = 0; i < 3; i++) {
        await tester.enterText(inputs.at(i), i == 0 ? '0765' : '0123');
      }
      await tester.tap(find.text('Change PIN').last);
      await tester.pumpAndSettle();
      expect(inputs, findsNothing);
      expect(find.text('Checking secure storage…'), findsOneWidget);
      store.result.complete(false);
      await tester.pumpAndSettle();
      expect(find.text('Incorrect PIN. Try again.'), findsOneWidget);
      expect(projections.join(), isNot(contains('0765')));
      expect(projections.join(), isNot(contains('0123')));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Ready'), findsOneWidget);
      bloc.ask(Action.changePin);
      await tester.pumpAndSettle();
      await tester.enterText(inputs.first, '0765');
      bloc.dismissInput();
      await tester.pumpAndSettle();
      expect(inputs, findsNothing);
    },
  );
}
