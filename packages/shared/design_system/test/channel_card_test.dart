import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final tv in [false, true]) {
    testWidgets('preview has one icon and room for its action tv=$tv', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(480, 720);
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final node = FocusNode();
      addTearDown(node.dispose);
      const label = 'An unusually long channel name with a regional suffix';
      for (final scale in [1.0, 2.0]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Channels',
              body: Column(
                children: [
                  GcChannelCard(
                    key: ValueKey(scale),
                    focusNode: node,
                    label: label,
                    preview: true,
                    detail: 'Preview',
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (scale == 1.0) {
          node.requestFocus();
          await tester.pumpAndSettle();
        }
        expect(node.hasPrimaryFocus, isTrue);
        final ring = tester.widget<AnimatedContainer>(
          find
              .descendant(
                of: find.byType(GcChannelCard),
                matching: find.byType(AnimatedContainer),
              )
              .first,
        );
        expect((ring.foregroundDecoration! as BoxDecoration).border, isNotNull);
        expect(find.byIcon(Icons.live_tv), findsOneWidget);
        expect(find.byType(Icon), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp(label)), findsOneWidget);
        final card = tester.getRect(find.byType(GcChannelCard));
        final title = tester.getRect(find.text(label));
        final action = tester.getRect(find.text('Preview'));
        expect(card.height, greaterThanOrEqualTo(64));
        expect(title.height, greaterThan(action.height));
        expect(title.top, greaterThan(card.top));
        expect(title.bottom, lessThan(action.top));
        expect(action.bottom, lessThan(card.bottom));
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('channel alignment, scale and focus tv=$tv', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      const labels = [
        'One',
        'The regional channel with a very long name',
        'News',
      ];
      const detail = 'Evening regional news and weather forecast';
      final nodes = [for (final _ in labels) FocusNode()];
      for (final node in nodes) {
        addTearDown(node.dispose);
      }
      final opened = <int>[];
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: GcPage(
            title: 'Channels',
            body: Row(
              children: [
                for (var i = 0; i < labels.length; i++)
                  Expanded(
                    child: GcChannelCard(
                      key: ValueKey(i),
                      label: labels[i],
                      detail: i == 2 ? detail : null,
                      focusNode: nodes[i],
                      onPressed: () => opened.add(i),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      nodes.first.requestFocus();
      await tester.pumpAndSettle();

      final cards = find.byType(GcChannelCard);
      Rect rect(int i) => tester.getRect(cards.at(i));
      var previous = 0.0;
      for (final scale in [1.0, 1.5, 2.0]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await tester.pumpAndSettle();
        final first = rect(0);
        expect(first.height, greaterThan(previous));
        previous = first.height;
        expect(first.height, GcChannelCard.height(tester.element(cards.first)));
        for (var i = 0; i < labels.length; i++) {
          final edge = rect(i);
          expect(edge.top, first.top);
          expect(edge.bottom, first.bottom);
          final icon = find.descendant(
            of: cards.at(i),
            matching: find.byIcon(Icons.live_tv),
          );
          expect(tester.getCenter(icon).dy, first.center.dy);
          final name = tester.getRect(find.text(labels[i]));
          expect(name.top, greaterThan(edge.top));
          expect(name.bottom, lessThan(edge.bottom));
          expect(find.bySemanticsLabel(RegExp(labels[i])), findsOneWidget);
        }
        final secondName = tester.getSize(find.text(labels[1]));
        expect(
          secondName.height,
          greaterThan(tester.getSize(find.text(labels.first)).height),
        );
        final programme = tester.getRect(find.text(detail));
        expect(
          programme.top,
          greaterThan(tester.getRect(find.text(labels.last)).bottom),
        );
        expect(programme.bottom, lessThan(first.bottom));
        expect(tester.takeException(), isNull);
        expect(nodes.first.hasPrimaryFocus, isTrue);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(nodes[1].hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(
        tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
      );
      await tester.pumpAndSettle();
      expect(opened, [1]);
      await tester.tap(find.text(detail));
      await tester.pumpAndSettle();
      expect(opened, [1, 2]);
      expect(rect(0).height, rect(2).height);
    });
  }
}
