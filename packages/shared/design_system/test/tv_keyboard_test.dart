import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusNode;
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Select reopens the TV keyboard without moving field focus', (
    tester,
  ) async {
    final name = FocusNode();
    final password = FocusNode();
    addTearDown(name.dispose);
    addTearDown(password.dispose);
    await tester.pumpWidget(
      GcApp(
        tv: true,
        home: GcPage(
          title: 'Setup',
          body: GcForm(
            children: [
              GcTextField(
                label: 'Name',
                autofocus: true,
                focusNode: name,
                onChanged: (_) {},
              ),
              GcPasswordField(
                label: 'Password',
                focusNode: password,
                onChanged: (_) {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final field in [name, password]) {
      expect(field.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      tester.testTextInput.hide();
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(field.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
  });
}
