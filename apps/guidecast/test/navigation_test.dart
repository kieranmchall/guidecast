import 'package:account_application/account_application.dart';
import 'package:account_domain/account_domain.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/main.dart';

class _Account implements AccountRepository {
  int attempts = 0;
  bool signedIn = false;
  @override
  Future<bool> restore() async => signedIn;
  @override
  Future<void> authenticate(
    ProviderLogin login, {
    String? approvedOrigin,
  }) async {
    attempts++;
    signedIn =
        login.password == 'demo-pass' &&
        login.username == 'sample' &&
        login.server.host == 'sample.invalid';
    if (!signedIn) throw SignInFailure.rejected;
  }

  @override
  void cancel() {}
}

void main() {
  for (final mode in ['keyboard', 'remote', 'pointer']) {
    testWidgets(
      'cold sign-in to the same menu, settings and display using $mode',
      (tester) async {
        final tv = mode == 'remote';
        final pointer = mode == 'pointer';
        tester.view.devicePixelRatio = tv ? 2 : 1;
        tester.view.physicalSize = tv
            ? const Size(1920, 1080)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final repo = _Account();
        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        Future<void> invoke(String label) async {
          if (pointer) {
            await tester.tap(find.text(label).last);
            await tester.pumpAndSettle();
          } else {
            await press(choose);
          }
        }

        Future<void> down() async {
          if (!pointer) await press(LogicalKeyboardKey.arrowDown);
        }

        Future<void> right() async {
          if (!pointer) await press(LogicalKeyboardKey.arrowRight);
        }

        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GuidecastRoot(signIn: SignIn(repo), onClose: () {}),
          ),
        );
        await tester.pumpAndSettle();
        for (final entry in {
          'Server address': 'sample.invalid',
          'Username': 'sample',
          'Password': 'demo-pass',
        }.entries) {
          if (pointer) {
            await tester.tap(
              entry.key == 'Password'
                  ? find.byType(GcPasswordField)
                  : find
                        .byType(GcTextField)
                        .at(entry.key == 'Username' ? 1 : 0),
            );
            await tester.pumpAndSettle();
          } else {
            final node = entry.key == 'Password'
                ? tester
                      .widget<GcPasswordField>(find.byType(GcPasswordField))
                      .focusNode
                : tester
                      .widget<GcTextField>(
                        find
                            .byType(GcTextField)
                            .at(entry.key == 'Username' ? 1 : 0),
                      )
                      .focusNode;
            expect(node!.hasFocus, isTrue);
          }
          // The remote path uses the platform text input connection, then only D-pad and OK.
          tester.testTextInput.enterText(entry.value);
          await tester.pumpAndSettle();
          await down();
        }
        await invoke('Sign in');
        expect(repo.attempts, 1);
        expect(find.byType(GcShelf), findsNothing);
        expect(find.byType(GcNavigationItem), findsNWidgets(6));
        for (var i = 0; i < 5; i++) {
          await right();
        }
        await invoke('Settings');
        await invoke('Control hints off');
        expect(find.text('Control hints on'), findsOneWidget);
        await down();
        await invoke('Check full screen');
        expect(find.text('Exit full screen'), findsOneWidget);
        if (tv) {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        } else {
          await invoke('Exit full screen');
        }
        await down();
        await invoke('Reset navigation');
        expect(find.text('Reset navigation?'), findsOneWidget);
        if (tv) {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        } else if (pointer) {
          await invoke('Cancel');
        } else {
          await press(LogicalKeyboardKey.escape);
        }
        expect(find.text('Control hints on'), findsOneWidget);
        if (tv) {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        } else if (pointer) {
          await invoke('Back to Home');
        } else {
          await press(LogicalKeyboardKey.escape);
        }
        expect(find.byType(GcShelf), findsNothing);
        expect(find.byType(GcNavigationItem), findsNWidgets(6));
        expect(repo.attempts, 1);
      },
    );
  }
}
