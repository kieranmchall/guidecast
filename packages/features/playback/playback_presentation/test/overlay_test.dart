import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show FocusManager, Size, StatefulWidget, State, BuildContext, Widget;
import 'package:flutter_test/flutter_test.dart';
import 'package:playback_presentation/playback_presentation.dart';

void main() {
  for (final tv in [false, true]) {
    testWidgets('aspect selector changes only the picture mode on $tv', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1680, 720);
      addTearDown(tester.view.reset);
      final aspect = PlaybackAspect();
      addTearDown(aspect.close);
      final commands = <String>[];
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: AspectPlayback(
            aspect: aspect,
            exit: () => commands.add('exit'),
            surface: (_) => const GcStatus(message: 'Picture'),
            controls: (primary) => [
              GcButton(
                label: 'Pause',
                focusNode: primary,
                onPressed: () => commands.add('pause'),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final picture = tester.element(find.text('Picture'));
      await tester.sendKeyEvent(
        tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
      );
      await tester.pumpAndSettle();
      for (final option in [
        GcPictureShape.wide,
        GcPictureShape.classic,
        GcPictureShape.cinema,
        GcPictureShape.automatic,
      ]) {
        await tester.tap(find.textContaining('Aspect ratio'));
        await tester.pumpAndSettle();
        for (final item in GcPictureShape.values)
          expect(find.text(item.label), findsOneWidget);
        await tester.tap(find.text(option.label));
        await tester.pumpAndSettle();
        expect(aspect.state, option);
        expect(
          tester.widget<GcVideoSlot>(find.byType(GcVideoSlot)).shape,
          option,
        );
        expect(tester.element(find.text('Picture')), same(picture));
      }
      await tester.tap(find.textContaining('Aspect ratio'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Pause'), findsOneWidget);
      expect(commands, isEmpty);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
    });
    testWidgets(
      'remote focus, held presses and reconnect respect the current tune on $tv',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1920, 720);
        addTearDown(tester.view.reset);
        final aspect = PlaybackAspect(), replacement = PlaybackAspect();
        addTearDown(aspect.close);
        addTearDown(replacement.close);
        final actions = <String>[];
        Future<void> show(PlaybackAspect store, {String? message}) async {
          await tester.pumpWidget(
            GcApp(
              tv: tv,
              home: AspectPlayback(
                aspect: store,
                message: message,
                surface: (_) => const GcStatus(message: 'Picture'),
                controls: (_) => const [],
                exit: () => actions.add('exit'),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        final choose = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        void focused(String label) {
          final current = FocusManager.instance.primaryFocus!.context!;
          expect(
            find.descendant(
              of: find.byWidget(current.widget),
              matching: find.text(label),
            ),
            findsOneWidget,
          );
        }

        await show(aspect);
        await press(choose);
        focused('Aspect ratio · Auto');
        await press(choose);
        focused('Auto');
        await press(LogicalKeyboardKey.arrowRight);
        await press(choose);
        expect(aspect.state, GcPictureShape.wide);
        focused('Aspect ratio · 16:9');
        await press(choose);
        focused('16:9');
        final held = await tester.startGesture(
          tester.getCenter(find.text('4:3')),
        );
        if (tv) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        }
        await tester.pumpAndSettle();
        await held.up();
        await tester.pumpAndSettle();
        focused('Aspect ratio · 16:9');
        expect(actions, isEmpty);
        expect(aspect.state, GcPictureShape.wide);
        await show(aspect, message: 'Reconnecting');
        await show(aspect);
        expect(
          tester.widget<GcVideoSlot>(find.byType(GcVideoSlot)).shape,
          GcPictureShape.wide,
        );
        await show(replacement);
        expect(
          tester.widget<GcVideoSlot>(find.byType(GcVideoSlot)).shape,
          GcPictureShape.automatic,
        );
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      },
    );
    testWidgets('overlay interactions retain one picture on $tv', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      final calls = <String>[];
      await tester.pumpWidget(GcApp(tv: tv, home: _Fixture(calls)));
      await tester.pumpAndSettle();
      final slot = find.byType(GcVideoSlot);
      final picture = tester.element(find.text('Picture'));
      final bounds = tester.getRect(slot);
      void unchanged() {
        expect(tester.element(find.text('Picture')), same(picture));
        expect(tester.getRect(slot), bounds);
      }

      bool focused(String label) {
        final current = FocusManager.instance.primaryFocus?.context;
        return current != null &&
            find
                .descendant(
                  of: find.byWidget(current.widget),
                  matching: find.text(label),
                )
                .evaluate()
                .isNotEmpty;
      }

      final select = tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter;
      final back = tv ? LogicalKeyboardKey.goBack : LogicalKeyboardKey.escape;
      Future<void> press(LogicalKeyboardKey key) async {
        if (key == LogicalKeyboardKey.goBack) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.sendKeyEvent(key);
        }
        await tester.pumpAndSettle();
      }

      Future<void> idle() async {
        await tester.pump(
          GcVideoSlot.inactivity + const Duration(milliseconds: 1),
        );
        await tester.pumpAndSettle();
      }

      await tester.sendKeyDownEvent(select);
      await tester.pumpAndSettle();
      expect(focused('Pause'), isTrue);
      await tester.sendKeyRepeatEvent(select);
      await idle();
      expect(calls, isEmpty);
      expect(focused('Pause'), isTrue);
      await tester.sendKeyUpEvent(select);
      await tester.pumpAndSettle();
      await press(LogicalKeyboardKey.arrowRight);
      expect(focused('Seek'), isTrue);
      await press(select);
      expect(calls, ['seek']);
      await press(LogicalKeyboardKey.arrowRight);
      await press(select);
      expect(find.text('Done'), findsOneWidget);
      await idle();
      expect(find.text('Done'), findsOneWidget);
      await press(back);
      expect(find.text('Done'), findsNothing);
      expect(focused('Pause'), isTrue);
      await press(back);
      expect(find.text('Pause'), findsNothing);
      expect(calls, ['seek']);
      unchanged();
      await tester.tap(slot);
      await tester.pumpAndSettle();
      expect(find.text('Pause'), findsOneWidget);
      expect(calls, ['seek']);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Pause')),
      );
      await idle();
      expect(find.text('Pause'), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(calls, ['seek', 'pause']);
      await idle();
      expect(find.text('Pause'), findsNothing);
      unchanged();
      await tester.tap(slot);
      await tester.pumpAndSettle();
      expect(focused('Pause'), isTrue);
      await tester.tap(find.text('Exit playback'));
      await tester.pumpAndSettle();
      expect(calls, ['seek', 'pause', 'exit']);
      await press(back);
      await press(back);
      expect(calls, ['seek', 'pause', 'exit', 'exit']);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
    });
  }
}

class _Fixture extends StatefulWidget {
  const _Fixture(this.calls);
  final List<String> calls;
  @override
  State<_Fixture> createState() => _FixtureState();
}

class _FixtureState extends State<_Fixture> {
  bool menu = false;
  @override
  Widget build(BuildContext context) => PlaybackOverlay(
    exit: () => widget.calls.add('exit'),
    surface: (_) => const GcStatus(message: 'Picture'),
    controls: (first) => <Widget>[
      GcButton(
        label: 'Pause',
        focusNode: first,
        onPressed: () => widget.calls.add('pause'),
      ),
      GcButton(label: 'Seek', onPressed: () => widget.calls.add('seek')),
      GcButton(label: 'Options', onPressed: () => setState(() => menu = true)),
    ],
    submenu: menu
        ? GcTransportBar(
            actions: [
              GcButton(
                label: 'Done',
                autofocus: true,
                onPressed: () => setState(() => menu = false),
              ),
            ],
          )
        : null,
    closeSubmenu: () => setState(() => menu = false),
  );
}
