import 'package:design_system/design_system.dart';
import 'package:design_system/src/focus.dart';
import 'package:design_system/src/foundations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'device language follows the preferred locale without territory',
    (tester) async {
      final platform = tester.binding.platformDispatcher;
      addTearDown(platform.clearLocalesTestValue);
      platform.localesTestValue = const [Locale('pt', 'BR'), Locale('es')];
      expect(GcApp.deviceLanguage(), 'pt');
      platform.localesTestValue = const [
        Locale.fromSubtags(
          languageCode: 'zh',
          scriptCode: 'Hant',
          countryCode: 'TW',
        ),
      ];
      expect(GcApp.deviceLanguage(), 'zh');
      platform.localesTestValue = const [];
      expect(GcApp.deviceLanguage(), isNull);
    },
  );

  testWidgets('prefill belongs to the draft and preserves typed corrections', (
    tester,
  ) async {
    final edits = <String>[];
    Future<void> show(String id, String value) => tester.pumpWidget(
      GcApp(
        home: GcPage(
          title: 'Form',
          body: GcTextField(
            key: ValueKey(id),
            label: 'Name',
            initialValue: value,
            onChanged: edits.add,
          ),
        ),
      ),
    );
    await show('a', 'First');
    expect(find.text('First'), findsOneWidget);
    await tester.enterText(find.byType(EditableText), 'Edit');
    await show('a', 'Updated');
    expect(find.text('Edit'), findsOneWidget);
    await show('b', 'Second');
    expect(find.text('Second'), findsOneWidget);
    expect(edits, ['Edit']);
  });

  testWidgets('locked groups keep their label and announce their lock', (
    tester,
  ) async {
    await tester.pumpWidget(
      GcApp(
        home: GcPage(
          title: 'Groups',
          body: GcButton(label: 'Films', locked: true, onPressed: () {}),
        ),
      ),
    );
    expect(find.byIcon(Icons.lock_outline), findsOneWidget);
    expect(find.text('Films'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Locked')), findsOneWidget);
  });
  testWidgets(
    'resizing across the breakpoint retains typed content and focus',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        GcApp(
          tv: false,
          home: GcPage(
            title: 'Page',
            body: GcSections(
              primary: GcTextField(label: 'Name', onChanged: (_) {}),
              secondary: const GcStatus(message: 'Message'),
            ),
          ),
        ),
      );
      final field = find.byType(EditableText);
      await tester.enterText(field, 'example');
      for (final width in [600.0, 1200.0]) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpAndSettle();
        expect(tester.widget<EditableText>(field).controller.text, 'example');
        expect(
          tester.widget<EditableText>(field).focusNode.hasPrimaryFocus,
          isTrue,
        );
      }
    },
  );

  testWidgets('desktop windows keep desktop spacing at the TV baseline', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1920, 1080);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Ready')));
    final roles = Roles.of(tester.element(find.byType(GcStatus)));
    expect(roles.tv, isFalse);
    expect(roles.contentInsets, const EdgeInsets.all(24));
    expect(roles.posterWidth, 156);
    expect(roles.railWidth, 76);
    expect(roles.sectionGap, 32);
    expect(roles.cardGap, 16);
    expect(roles.browseInset, 16);
  }, variant: TargetPlatformVariant.desktop());

  test('roles match the shared spacing contract', () {
    for (final tv in [false, true]) {
      final roles = Roles(tv: tv);
      expect(roles.pageMargin, tv ? 48 : 24);
      expect(
        [
          roles.sectionGap,
          roles.panelInset,
          roles.cardGap,
          roles.controlGap,
          roles.iconGap,
          roles.metadataGap,
        ],
        [32, 16, 16, 8, 8, 4],
      );
    }
  });

  testWidgets(
    'short widescreen TV adapts without changing desktop or text scale',
    (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      const home = GcPage(
        title: 'Page',
        body: GcStatus(message: 'Test'),
      );
      Roles roles() => Roles.of(tester.element(find.text('Page')));
      await tester.pumpWidget(const GcApp(tv: false, home: home));
      expect(roles().posterWidth, 156);
      expect(roles().sectionGap, 32);
      await tester.pumpWidget(const GcApp(tv: true, home: home));
      await tester.pumpAndSettle();
      expect(roles().posterWidth, 116);
      expect(roles().contentInsets.left, 24);
      expect(roles().pageInsets.left, 48);
      expect(roles().target, 48);
      expect(roles().sectionGap, 12);
      expect(roles().copyWith(panelInset: 8).posterWidth, 116);
      expect(roles().copyWith(panelInset: 8).browseInset, 12);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      await tester.pumpAndSettle();
      expect(roles().posterWidth, 156);
      expect(roles().timelineRow(tester.element(find.text('Page'))), 84);
      tester.view.physicalSize = const Size(2560, 1440);
      await tester.pumpAndSettle();
      expect(roles().pageMargin, 48);
      expect(roles().target, 64);
      expect(roles().sectionGap, 32);
    },
  );

  testWidgets('one token moves content in both panel and message', (
    tester,
  ) async {
    const roles = Roles(tv: false);
    const body = GcPanel(
      title: 'Panel',
      child: GcStatus(message: 'Message'),
    );
    for (final inset in [16.0, 24.0]) {
      await tester.pumpWidget(
        GcApp(
          home: Theme(
            data: roles.copyWith(panelInset: inset).theme(),
            child: body,
          ),
        ),
      );
      final title = tester.getTopLeft(find.text('Panel'));
      final status = tester.getTopLeft(find.byType(GcStatus));
      final icon = tester.getTopLeft(find.byType(Icon));
      expect(title.dx, inset);
      expect(icon.dx - status.dx, inset);
    }
  });

  testWidgets('safe area and margin take the greater value per edge', (
    tester,
  ) async {
    tester.view.padding = const FakeViewPadding(
      left: 60,
      right: 8,
      top: 10,
      bottom: 72,
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const GcApp(
        tv: false,
        home: GcPage(
          title: 'Page',
          body: GcForm(
            children: [
              GcForm(children: [GcStatus(message: 'Nested')]),
            ],
          ),
        ),
      ),
    );
    final viewport = tester.getRect(find.byType(SingleChildScrollView));
    expect(viewport, const Rect.fromLTRB(60, 24, 776, 528));
    expect(tester.getTopLeft(find.byType(GcStatus)).dx, 60);
    expect(tester.getTopRight(find.byType(GcStatus)).dx, 776);
  });

  testWidgets('large text stacks panels and keeps focused control visible', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.physicalSize = const Size(400, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      GcApp(
        home: GcPage(
          title: 'Page',
          body: GcSections(
            primary: GcPanel(
              title: 'First',
              child: GcForm(
                children: [
                  GcButton(label: 'Start', autofocus: true, onPressed: () {}),
                  const GcStatus(
                    message: 'Some text that wraps onto multiple lines.',
                  ),
                ],
              ),
            ),
            secondary: GcPanel(
              title: 'Second',
              child: GcButton(label: 'Next', onPressed: () {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('Second')).dy,
      greaterThan(tester.getBottomLeft(find.text('First')).dy),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(tester.getBottomRight(find.text('Next')).dy, lessThanOrEqualTo(476));
    expect(find.text('Next').hitTestable(), findsOneWidget);
  });

  testWidgets('fields announce labels, obscure passwords and dispatch edits', (
    tester,
  ) async {
    String? changed;
    await tester.pumpWidget(
      GcApp(
        home: GcPage(
          title: 'Page',
          body: GcForm(
            children: [
              GcTextField(
                label: 'Address',
                error: 'Invalid address',
                onChanged: (_) {},
              ),
              GcPasswordField(
                label: 'Passphrase',
                onChanged: (value) => changed = value,
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.bySemanticsLabel(RegExp('Address')), findsOneWidget);
    expect(find.text('Invalid address'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Passphrase')), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'example');
    expect(changed, 'example');
    expect(
      tester.widget<EditableText>(find.byType(EditableText).last).obscureText,
      isTrue,
    );
  });

  testWidgets('focus and selection differ and disabled controls are skipped', (
    tester,
  ) async {
    var presses = 0;
    await tester.pumpWidget(
      GcApp(
        home: GcPage(
          title: 'Page',
          body: GcForm(
            children: [
              GcButton(label: 'Start', autofocus: true, onPressed: () {}),
              const GcButton(label: 'Disabled', onPressed: null),
              GcButton(
                label: 'Chosen',
                selected: true,
                onPressed: () => presses++,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check), findsOneWidget);
    expect(find.bySemanticsLabel('Chosen'), findsOneWidget);
    await tester.tap(find.text('Disabled'));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(presses, 1);
    expect(find.byIcon(Icons.check), findsOneWidget);
  });

  testWidgets(
    'video surface stays inert, focused frame activates, controls stay safe',
    (tester) async {
      var count = 0;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 600);
      addTearDown(tester.view.reset);
      const key = ValueKey('pixels');
      Widget slot(bool fullScreen) => GcVideoSlot(
        fullScreen: fullScreen,
        surface: (_) => const Placeholder(key: key),
        label: 'Watch preview',
        onPressed: () => count++,
        controls: GcButton(label: 'Pause', onPressed: () {}),
      );
      await tester.pumpWidget(
        GcApp(
          tv: true,
          home: GcPage(title: 'Preview', body: slot(false)),
        ),
      );
      final size = tester.getSize(find.byKey(key));
      expect(size.aspectRatio, closeTo(16 / 9, 0.001));
      expect(find.bySemanticsLabel('Watch preview'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final ring = find
          .descendant(
            of: find.byType(FocusRing).first,
            matching: find.byType(AnimatedContainer),
          )
          .first;
      final decoration =
          tester.widget<AnimatedContainer>(ring).foregroundDecoration!
              as BoxDecoration;
      expect(decoration.border, isNotNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(count, 1);
      tester.view.padding = const FakeViewPadding(bottom: 76);
      await tester.pumpWidget(GcApp(tv: true, home: slot(true)));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byKey(key)),
        const Rect.fromLTWH(0, 0, 800, 600),
      );
      expect(tester.getBottomLeft(find.byType(GcButton)).dy, 524);
      expect(tester.getBottomLeft(find.byType(GcButton)).dx, 48);
    },
  );
}
