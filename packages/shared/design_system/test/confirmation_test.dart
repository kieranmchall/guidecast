import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show BuildContext, StatelessWidget, Widget;
import 'package:flutter_test/flutter_test.dart';

class _Example extends StatelessWidget {
  const _Example(this.reply, {this.confirm = "Yes", this.scope});
  final GcConfirmationScope? scope;
  final String? confirm;
  final void Function(bool) reply;
  @override
  Widget build(BuildContext context) => GcPage(
    title: 'Dialog',
    body: GcButton(
      label: 'Start',
      onPressed: () async => reply(
        await (scope?.ask ?? GcConfirmation.ask)(
          context,
          title: 'Proceed?',
          message: 'Check this decision.',
          cancel: 'Back',
          confirm: confirm,
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('owned confirmations can expire before their first frame', (
    tester,
  ) async {
    final scope = GcConfirmationScope();
    final replies = <bool>[];
    await tester.pumpWidget(GcApp(home: _Example(replies.add, scope: scope)));
    await tester.tap(find.text('Start'));
    scope.dismiss();
    await tester.pumpAndSettle();
    expect(find.text('Yes'), findsNothing);
    expect(replies, [false]);
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Yes'));
    await tester.pumpAndSettle();
    scope.dismiss();
    expect(replies, [false, true]);
    expect(find.text('Start'), findsOneWidget);
  });

  testWidgets('a notice can only be dismissed', (tester) async {
    final replies = <bool>[];
    await tester.pumpWidget(GcApp(home: _Example(replies.add, confirm: null)));
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(find.text('Yes'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(replies, [false]);
  });
  testWidgets(
    'confirmation defaults to the safe action and requires explicit traversal',
    (tester) async {
      final outcomes = <bool>[];
      await tester.pumpWidget(GcApp(home: _Example(outcomes.add)));
      for (final action in [
        LogicalKeyboardKey.escape,
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.select,
      ]) {
        await tester.tap(find.text('Start'));
        await tester.pumpAndSettle();
        if (action == LogicalKeyboardKey.select) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
        }
        await tester.sendKeyEvent(action);
        await tester.pumpAndSettle();
      }
      expect(outcomes, [false, false, true]);
    },
  );
}
