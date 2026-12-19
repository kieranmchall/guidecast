import 'dart:io';
import 'dart:ui' as ui show ImageByteFormat;

import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Results implements GcResultFeed {
  _Results(this.count, this.reveal, this.open);
  @override
  final int count;
  @override
  final void Function(int, int) reveal;
  final void Function(int) open;
  @override
  Widget? Function(int) get card =>
      (index) => GcChannelCard(
        key: ValueKey(index),
        label: 'Channel $index',
        onPressed: () => open(index),
      );
}

class _Library implements GcPosterFeed, GcGroupFeed {
  @override
  int count = 6;
  @override
  int get selectedIndex => 1;
  @override
  int get editingIndex => 1;
  int? activated;
  @override
  get itemAt =>
      (int index) => (
        id: '$index',
        label: 'Film $index',
        detail: null,
        activate: () {
          activated = index;
        },
      );
  @override
  get poster =>
      (int _, Future<void> released) async => null;
  @override
  get rows =>
      (int start, int limit) => [
        for (var i = start; i < start + limit && i < 3; i++)
          (id: 'g$i', label: 'Group $i', locked: false, hidden: false),
      ];
}

const left = LogicalKeyboardKey.arrowLeft;
const right = LogicalKeyboardKey.arrowRight;
const up = LogicalKeyboardKey.arrowUp;
const down = LogicalKeyboardKey.arrowDown;

FocusNode node(WidgetTester tester, String label) =>
    Focus.of(tester.element(find.text(label)));

Future<void> capture(WidgetTester tester, String name) async {
  final path = Platform.environment['GUIDECAST_EVIDENCE'];
  if (path == null) return;
  final shot = captureImage(tester.element(find.byType(GcApp)));
  await tester.runAsync(() async {
    final image = await shot;
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    await File('$path/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    Future<ByteData> font(String name) async {
      final file = File(
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
      );
      return ByteData.sublistView(await file.readAsBytes());
    }

    await (FontLoader('Roboto')
          ..addFont(font('Roboto-Regular.ttf'))
          ..addFont(font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(font('MaterialIcons-Regular.otf'))).load();
  });

  for (final tv in [false, true]) {
    final device = tv ? 'android' : 'macos';
    final platform = tv ? 'tv' : 'desktop';
    final choose = tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter;

    Future<void> mount(WidgetTester tester, Widget home) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(GcApp(tv: tv, home: home));
      await tester.pumpAndSettle();
    }

    Future<void> press(
      WidgetTester tester,
      LogicalKeyboardKey key,
      String label,
    ) async {
      await tester.sendKeyEvent(key, platform: device);
      await tester.pumpAndSettle();
      expect(
        node(tester, label).hasPrimaryFocus,
        isTrue,
        reason: 'Expected $label after $key',
      );
    }

    Future<void> edge(
      WidgetTester tester,
      LogicalKeyboardKey key,
      String label,
    ) async {
      final focus = node(tester, label);
      final origin = tester.getRect(find.text(label));
      await press(tester, key, label);
      await tester.sendKeyDownEvent(key, platform: device);
      for (var i = 0; i < 4; i++) {
        await tester.sendKeyRepeatEvent(key, platform: device);
        await tester.pump();
      }
      await tester.sendKeyUpEvent(key, platform: device);
      await tester.pumpAndSettle();
      expect(focus.hasPrimaryFocus, isTrue);
      expect(tester.getRect(find.text(label)), origin);
      expect(find.text(label).hitTestable(), findsOneWidget);
    }

    GcButton button(String label) => GcButton(label: label, onPressed: () {});

    testWidgets(
      '$platform Home shelves and transport actions own only Left and Right',
      (tester) async {
        final fallback = FocusNode();
        addTearDown(fallback.dispose);
        final opened = <String>[];
        Widget shelf(List<String> names) => GcShelf(
          title: 'Continue Watching',
          fallback: fallback,
          children: [
            for (final name in names)
              GcTile(
                key: ValueKey(name),
                label: name,
                symbol: GcSymbol.movies,
                onPressed: () => opened.add(name),
              ),
          ],
        );
        for (final names in [
          ['First', 'Middle', 'Last'],
          ['Only'],
        ]) {
          for (final transport in [false, true]) {
            await mount(
              tester,
              GcPage(
                title: 'Library',
                body: GcSectionsList(
                  children: [
                    button('Above'),
                    if (transport)
                      GcTransportBar(
                        actions: [
                          for (final name in names)
                            GcButton(
                              label: name,
                              onPressed: () => opened.add(name),
                            ),
                        ],
                      )
                    else
                      shelf(names),
                    button('Below'),
                  ],
                ),
              ),
            );
            for (final name in names) {
              node(tester, name).requestFocus();
              await tester.pumpAndSettle();
              if (name == names.first) await edge(tester, left, name);
              if (name == names.last) await edge(tester, right, name);
              await press(tester, choose, name);
              expect(opened.last, name);
              await press(tester, up, 'Above');
              node(tester, name).requestFocus();
              await tester.pumpAndSettle();
              await press(tester, down, 'Below');
            }
          }
        }
      },
    );

    testWidgets(
      '$platform Search traverses newly loaded results, clamps momentum and reverses',
      (tester) async {
        final memory = GcResultMemory();
        var count = 6;
        int? opened;
        await mount(
          tester,
          GcPage(
            title: 'Search',
            body: GcSectionsList(
              children: [
                button('Above'),
                StatefulBuilder(
                  builder: (_, update) => GcResultRow(
                    memory: memory,
                    title: 'Channels',
                    feed: _Results(count, (_, last) {
                      if (last == 5 && count == 6) update(() => count = 15);
                    }, (index) => opened = index),
                  ),
                ),
                button('Below'),
                for (var i = 0; i < 8; i++) button('Extra $i'),
              ],
            ),
          ),
        );
        node(tester, 'Channel 0').requestFocus();
        await tester.pumpAndSettle();
        await edge(tester, left, 'Channel 0');
        for (var i = 1; i < 15; i++) {
          await press(tester, right, 'Channel $i');
        }
        await edge(tester, right, 'Channel 14');
        final point = tester.getCenter(find.text('Channel 14'));
        final before = tester.getTopLeft(find.text('Above'));
        for (final delta in [140.0, 70.0, 24.0, 8.0]) {
          await tester.sendEventToBinding(
            PointerScrollEvent(position: point, scrollDelta: Offset(delta, 4)),
          );
          await tester.pump();
        }
        await tester.trackpadFlingFrom(point, const Offset(-160, 0), 1400);
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(find.text('Above')), before);
        await press(tester, choose, 'Channel 14');
        expect(opened, 14);
        await capture(tester, '$platform-search');
        await press(tester, left, 'Channel 13');
        await press(tester, down, 'Below');
      },
    );

    testWidgets(
      '$platform vertical picker keeps both exits and skips empty lists',
      (tester) async {
        String? selected;
        Future<void> show(List<String> entries) => mount(
          tester,
          Scaffold(
            body: Center(
              child: Row(
                children: [
                  IntrinsicWidth(child: button('Left')),
                  Expanded(
                    child: GcChoices(
                      key: ValueKey(entries.length),
                      entries: [
                        for (final name in entries)
                          (
                            id: name,
                            label: name,
                            choose: () {
                              selected = name;
                            },
                          ),
                      ],
                    ),
                  ),
                  IntrinsicWidth(child: button('Right')),
                ],
              ),
            ),
          ),
        );
        for (final names in [
          ['First', 'Middle', 'Last'],
          ['Only'],
        ]) {
          await show(names);
          for (final name in names) {
            node(tester, name).requestFocus();
            await tester.pumpAndSettle();
            if (name == names.first) await edge(tester, up, name);
            if (name == names.last) await edge(tester, down, name);
            await press(tester, choose, name);
            expect(selected, name);
            await press(tester, left, 'Left');
            node(tester, name).requestFocus();
            await tester.pumpAndSettle();
            await press(tester, right, 'Right');
          }
        }
        await show([]);
        node(tester, 'Left').requestFocus();
        await tester.pumpAndSettle();
        await press(tester, right, 'Right');
      },
    );

    testWidgets(
      '$platform a default picker keeps Right as the exit to form actions',
      (tester) async {
        await mount(
          tester,
          GcPage(
            title: 'Series',
            body: GcForm(
              children: [
                GcChoices(
                  entries: [(id: 'one', label: 'Season one', choose: () {})],
                ),
                button('Add to favourites'),
                for (var i = 0; i < 10; i++) button('More $i'),
              ],
            ),
          ),
        );
        await edge(tester, up, 'Season one');
        await edge(tester, down, 'Season one');
        final point = tester.getCenter(find.text('Season one'));
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: point,
            scrollDelta: const Offset(0, 200),
          ),
        );
        await tester.trackpadFlingFrom(point, const Offset(0, -180), 1600);
        await tester.pumpAndSettle();
        expect(tester.getCenter(find.text('Season one')), point);
        expect(node(tester, 'Season one').hasPrimaryFocus, isTrue);
        await press(tester, right, 'Add to favourites');
        await press(tester, up, 'Season one');
      },
    );

    testWidgets(
      '$platform only a fresh Down leaves the last choice for a form action',
      (tester) async {
        await mount(
          tester,
          GcPage(
            title: 'Series',
            body: GcForm(
              children: [
                GcChoices(
                  downToAction: true,
                  entries: [
                    for (final name in ['First', 'Middle', 'Last'])
                      (id: name, label: name, choose: () {}),
                  ],
                ),
                button('Favourite'),
                button('Retry'),
              ],
            ),
          ),
        );
        await edge(tester, up, 'First');
        await tester.sendKeyDownEvent(down, platform: device);
        await tester.pumpAndSettle();
        expect(node(tester, 'Middle').hasPrimaryFocus, isTrue);
        for (var i = 0; i < 4; i++) {
          await tester.sendKeyRepeatEvent(down, platform: device);
          await tester.pumpAndSettle();
          expect(node(tester, 'Last').hasPrimaryFocus, isTrue);
        }
        await tester.sendKeyUpEvent(down, platform: device);
        await press(tester, down, 'Favourite');
        await press(tester, up, 'Last');
        await press(tester, up, 'Middle');
        await press(tester, right, 'Favourite');
      },
    );

    testWidgets(
      '$platform Settings stops at the menu ends, skipping disabled actions',
      (tester) async {
        await mount(
          tester,
          GcPage(
            title: 'Settings',
            body: GcSectionsList(
              children: [
                button('Outside'),
                GcForm(
                  menu: true,
                  children: [
                    button('Hints'),
                    const GcButton(label: 'Disabled', onPressed: null),
                    button('Back'),
                  ],
                ),
                button('Footer'),
              ],
            ),
          ),
        );
        node(tester, 'Hints').requestFocus();
        await tester.pumpAndSettle();
        await edge(tester, up, 'Hints');
        await press(tester, down, 'Back');
        await edge(tester, down, 'Back');
        await press(tester, up, 'Hints');
      },
    );

    testWidgets(
      '$platform station picker reaches paging without leaving on repeated Down',
      (tester) async {
        final paging = ValueNotifier(false);
        addTearDown(paging.dispose);
        await mount(
          tester,
          GcPage(
            title: 'Guide',
            body: GcForm(
              children: [
                button('Search'),
                GcForm(
                  menu: true,
                  children: [button('First station'), button('Second station')],
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: paging,
                  builder: (_, show, _) => GcGuideActions(
                    children: [if (show) button('More stations')],
                  ),
                ),
                button('Apply offsets'),
              ],
            ),
          ),
        );
        paging.value = true;
        await tester.pumpAndSettle();
        node(tester, 'First station').requestFocus();
        await tester.pumpAndSettle();
        await edge(tester, up, 'First station');
        await press(tester, down, 'Second station');
        await edge(tester, down, 'Second station');
        await press(tester, right, 'More stations');
      },
    );

    testWidgets(
      '$platform browse rail and grid use the safe viewport on resize',
      (tester) async {
        final back = FocusNode();
        addTearDown(back.dispose);
        const actions = [
          GcSymbol.home,
          GcSymbol.live,
          GcSymbol.movies,
          GcSymbol.series,
          GcSymbol.search,
          GcSymbol.settings,
        ];
        final nodes = {for (final action in actions) action: FocusNode()};
        for (final node in nodes.values) {
          addTearDown(node.dispose);
        }
        final opened = <GcSymbol>[];
        final feed = _Library();
        await mount(
          tester,
          GcBrowseShell(
            section: GcSymbol.series,
            memory: GcBrowseMemory(),
            items: [
              for (final action in actions)
                (
                  label: action.name,
                  icon: action,
                  open: () => opened.add(action),
                  focus: nodes[action],
                ),
            ],
            child: GcGroupsPane(
              title: 'Series',
              selected: null,
              back: back,
              groups: feed,
              select: (_) => fail('Unexpected group selection'),
              child: GcCollection(section: GcSymbol.series, feed: feed),
            ),
          ),
        );
        void checkLayout(Rect safe) {
          final groups = tester.getRect(find.byType(GcGroupsPane));
          final grid = tester.getRect(find.byType(GcCollection));
          final home = tester.getCenter(find.byTooltip('home'));
          expect(home.dx, (safe.left + groups.left) / 2);
          expect(groups.top, safe.top);
          expect(groups.bottomRight, safe.bottomRight);
          expect(grid.top, safe.top);
          expect(grid.bottomRight, safe.bottomRight);
        }

        void checkAction(GcSymbol action, Rect safe) {
          final target = find.byTooltip(action.name);
          final rect = tester.getRect(target);
          expect(target.hitTestable(), findsOneWidget);
          expect(rect.intersect(safe), rect);
          expect(rect.shortestSide, greaterThanOrEqualTo(48));
        }

        final normal = tester.view.physicalSize;
        checkLayout(Offset.zero & normal);
        expect(tester.getSize(find.byTooltip('settings')).height, tv ? 64 : 48);
        const compact = Size(860, 360);
        tester.view.physicalSize = compact;
        nodes[GcSymbol.home]!.requestFocus();
        await tester.pumpAndSettle();
        checkLayout(Offset.zero & compact);
        for (final action in actions) {
          checkAction(action, Offset.zero & compact);
        }
        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key, platform: device);
          await tester.pumpAndSettle();
        }

        // Traverse the whole first row. The last poster meets the right
        // edge and its complete focus outline must remain inside the grid.
        back.requestFocus();
        await tester.pumpAndSettle();
        final grid = tester.getRect(find.byType(GcCollection));
        final lastColumn = tv ? 4 : 2;
        for (var i = 0; i <= lastColumn; i++) {
          await press(tester, right, 'Film $i');
          final rect = node(tester, 'Film $i').rect;
          expect(rect.intersect(grid), rect);
          if (i == lastColumn) expect(rect.right, closeTo(grid.right, .01));
        }
        await edge(tester, right, 'Film $lastColumn');
        await capture(tester, '$platform-grid-end');
        nodes[GcSymbol.home]!.requestFocus();
        await tester.pumpAndSettle();

        for (final action in actions) {
          if (action != GcSymbol.home) await key(down);
          expect(nodes[action]!.hasPrimaryFocus, isTrue);
          await key(choose);
        }
        expect(opened, actions);
        await key(down);
        expect(nodes[GcSymbol.settings]!.hasPrimaryFocus, isTrue);
        await capture(tester, '$platform-rail-settings');

        // Short rails can reclaim space between buttons before scrolling.
        tester.view.padding = const FakeViewPadding(
          left: 12,
          top: 20,
          right: 8,
          bottom: 24,
        );
        await tester.pumpAndSettle();
        const safe = Rect.fromLTRB(12, 20, 852, 336);
        checkLayout(safe);
        for (final action in actions) {
          checkAction(action, safe);
        }
        await capture(tester, '$platform-rail-safe-settings');
        // When even the compact rail cannot fit, reveal either focused end.
        tester.view.physicalSize = const Size(860, 320);
        await tester.pumpAndSettle();
        const short = Rect.fromLTRB(12, 20, 852, 296);
        checkLayout(short);
        checkAction(GcSymbol.settings, short);
        await tester.tap(
          find.byTooltip('settings'),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        expect(opened, [...actions, GcSymbol.settings]);
        for (final action in actions.reversed.skip(1)) {
          await key(up);
          expect(nodes[action]!.hasPrimaryFocus, isTrue);
          checkAction(action, short);
        }
        tester.view.physicalSize = compact;
        await tester.pumpAndSettle();
        await capture(tester, '$platform-rail-safe-home');
        tester.view.resetPadding();
        tester.view.physicalSize = normal;
        await tester.pumpAndSettle();
        checkLayout(Offset.zero & normal);
        expect(nodes[GcSymbol.home]!.hasPrimaryFocus, isTrue);
      },
    );

    testWidgets(
      '$platform mixed-axis wheel momentum stays in a narrow browser',
      (tester) async {
        final menu = FocusNode();
        addTearDown(menu.dispose);
        final feed = _Library();
        for (final editor in [false, true]) {
          await mount(
            tester,
            GcBrowseShell(
              key: ValueKey(editor),
              section: GcSymbol.movies,
              memory: GcBrowseMemory(),
              items: const [],
              child: editor
                  ? GcGroupsPane.editor(
                      title: 'Manage groups',
                      selected: 'g1',
                      groups: feed,
                      select: (_) {},
                      menuFocus: menu,
                      menu: GcButton(
                        label: 'Manage',
                        focusNode: menu,
                        onPressed: () {},
                      ),
                    )
                  : GcCollection(section: GcSymbol.movies, feed: feed),
            ),
          );
          tester.view.physicalSize = const Size(660, 720);
          await tester.pumpAndSettle();
          final item = find.text(editor ? 'Manage' : 'Film 0');
          final origin = tester.getCenter(item);
          expect(item.hitTestable(), findsOneWidget);
          for (final dy in [-180.0, -60.0, -30.0]) {
            await tester.sendEventToBinding(
              PointerScrollEvent(position: origin, scrollDelta: Offset(15, dy)),
            );
            await tester.pumpAndSettle();
            expect(tester.getCenter(item), origin);
          }
        }
      },
    );

    testWidgets(
      '$platform groups, grid and incomplete final row retain the active cell',
      (tester) async {
        final back = FocusNode();
        addTearDown(back.dispose);
        final feed = _Library();
        await mount(
          tester,
          GcBrowseShell(
            section: GcSymbol.movies,
            memory: GcBrowseMemory(),
            items: const [],
            child: GcGroupsPane(
              title: 'Movies',
              selected: 'g1',
              back: back,
              groups: feed,
              select: (_) => fail('spurious selection'),
              child: GcCollection(
                section: GcSymbol.movies,
                feed: feed,
                header: button('Header'),
                footer: button('Footer'),
              ),
            ),
          ),
        );
        back.requestFocus();
        await tester.pumpAndSettle();
        await press(tester, up, 'Group 2');
        await press(tester, down, 'All visible');
        for (var i = 0; i < 3; i++) await press(tester, down, 'Group $i');
        await press(tester, down, 'All visible');
        await press(tester, up, 'Group 2');
        await press(tester, up, 'Group 1');
        final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
        final columns =
            (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
                .crossAxisCount;
        final missing = columns - 1;
        expect(missing, lessThan(feed.count));
        expect(missing + columns, greaterThanOrEqualTo(feed.count));
        node(tester, 'Film $missing').requestFocus();
        await tester.pumpAndSettle();
        await edge(tester, up, 'Film $missing');
        await edge(tester, down, 'Film $missing');
        await edge(tester, right, 'Film $missing');
        await press(tester, choose, 'Film $missing');
        expect(feed.activated, missing);
        await capture(tester, '$platform-grid');
        for (var i = missing - 1; i >= 0; i--)
          await press(tester, left, 'Film $i');
        await press(tester, left, 'Group 1');
        await press(tester, right, 'Film 0');
        await press(tester, down, 'Film $columns');
        await edge(tester, down, 'Film $columns');
        await press(tester, up, 'Film 0');
      },
    );
  }
}
