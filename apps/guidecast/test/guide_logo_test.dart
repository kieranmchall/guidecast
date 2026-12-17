import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/widgets.dart' show FocusNode, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guide_application/guide_application.dart';
import 'package:guide_data/guide_data.dart';
import 'package:guide_presentation/guide_presentation.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

// Synthetic 48x24 red and 24x48 blue PNGs with a transparent top-left notch.
final _wide = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAADAAAAAYCAYAAAC8/X7cAAAAQUlEQVR4nO3PIQEAIADAMGoQgv6hCAEhEBdM3H9jrzkeO2Wv8wAAAAAA7QBAPQBQDwDUAwD1AEA9AFAPANQD3wMuBvdZCHoAwlIAAAAASUVORK5CYII=',
);
final _tall = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAABgAAAAwCAYAAAALiLqjAAAAOklEQVR4nO3NMREAMAgAMbxUSf1LQUQrgYGF4zL8+olzM4pep2oOAAAAgDFAawAAAAAAAAAAAADWAB8mXuAIS3ZmPgAAAABJRU5ErkJggg==',
);
final _now = DateTime.utc(2026, 1, 1, 9);

NetworkResponse _reply(List<int> bytes) =>
    NetworkResponse(200, NetworkHeaders({}), Stream.value(bytes));

class _Groups implements GcGroupFeed {
  @override
  int get editingIndex => 0;
  @override
  int get selectedIndex => 0;
  @override
  List<({String id, String label, bool locked, bool hidden})> Function(int, int)
  get rows =>
      (offset, limit) => const [
        (id: 'g', label: 'Region', locked: false, hidden: false),
        (id: 'h', label: 'More', locked: false, hidden: false),
      ].skip(offset).take(limit).toList();
}

class _Fixture {
  _Fixture(FakeNetworkTransport transport) {
    network = ScopedNetworkClient(
      transport,
      policy,
      NetworkLimits(maxRetries: 0),
    );
    addTearDown(network.close);
    addTearDown(vault.close);
  }
  final policy = OriginPolicy();
  late final NetworkClient network;
  final vault = FakeVaultStore().open(VaultAccount.generate());
  Future<void> prepare() => vault.replace(
    ProviderCredentials(
      'https://fixture.invalid/service',
      'fixture-user',
      'fixture-password',
    ),
  );
  LocalSchedule schedule(LocalDatabase db) => LocalSchedule(
    db,
    ProviderGuide(db, network, vault),
    network,
    vault,
    policy,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    Future<ByteData> font(String name) => File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
    ).readAsBytes().then(ByteData.sublistView);
    await (FontLoader('Roboto')
          ..addFont(font('Roboto-Regular.ttf'))
          ..addFont(font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(font('MaterialIcons-Regular.otf'))).load();
  });

  test('live import, SQLite reopen and refresh retain only current logos without EPG', () async {
    final dir = Directory.systemTemp.createTempSync('guide_logo_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/library.sqlite';
    var reference = 'icons/wide.png';
    final images = <NetworkRequest>[];
    final fixture = _Fixture(
      FakeNetworkTransport((request, _) {
        final action = request.uri.queryParameters['action'];
        if (action == 'get_live_categories') {
          return _reply(
            utf8.encode('[{"category_id":"9","category_name":"Region"}]'),
          );
        }
        if (action == 'get_live_streams') {
          return _reply(
            utf8.encode(
              '[{"stream_id":1,"category_id":9,"name":"One","stream_icon":"$reference"}]',
            ),
          );
        }
        images.add(request);
        return _reply(request.uri.path.endsWith('/wide.png') ? _wide : _tall);
      }),
    );
    await fixture.prepare();
    for (final reopen in [false, true]) {
      final db = openLocalDatabase(path);
      final catalogue = XtreamCatalogue(db, fixture.network, fixture.vault);
      final source = fixture.schedule(db);
      Future<void> verify(Uint8List expected) async {
        final row = source
            .readWindow('9', 0, 4, _now, _now.add(const Duration(hours: 2)))
            .single;
        expect(row.slots.single.show, isNull);
        expect(await source.logo(row.id), expected);
      }

      try {
        if (!reopen) await catalogue.importSection(Shelf.live).drain<void>();
        await verify(_wide);
        if (reopen) {
          reference = 'https://fixture.invalid/tall.png';
          await catalogue.importSection(Shelf.live).drain<void>();
          await verify(_tall);
          reference = 'https://static.example.org/wide.png';
          await catalogue.importSection(Shelf.live).drain<void>();
          await verify(_wide);
        }
      } finally {
        source.cancelLogos();
        catalogue.cancel();
        db.close();
      }
    }
    expect(images.map((r) => r.uri.toString()), [
      'https://fixture.invalid/service/icons/wide.png',
      'https://fixture.invalid/service/icons/wide.png',
      'https://fixture.invalid/tall.png',
      'https://static.example.org/wide.png',
    ]);
    expect(images.map((r) => r.publicArtwork), [false, false, false, true]);
    for (final request in images) {
      expect(request.allowRedirects, isFalse);
      expect(request.headers.isEmpty, isTrue);
      expect(request.body, isNull);
    }
  });

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform logos remain attached through resize, scrolling and relock',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        final normal = tv ? const Size(1280, 720) : const Size(1024, 768);
        tester.view.physicalSize = normal;
        addTearDown(tester.view.reset);
        final db = MemoryDatabase();
        addTearDown(db.close);
        final held = Completer<NetworkResponse>();
        final relocked = Completer<NetworkResponse>();
        final requested = <String>[];
        final transport = FakeNetworkTransport((request, _) {
          requested.add(request.uri.path);
          return switch (request.uri.path) {
            '/wide.png' => _reply(_wide),
            '/tall.png' => _reply(_tall),
            '/broken.png' => _reply([1, 2, 3]),
            '/held.png' => held.future,
            '/late.png' => relocked.future,
            _ => throw NetworkFailure.refused,
          };
        });
        final fixture = _Fixture(transport);
        await fixture.prepare();
        void publish({bool refreshed = false}) {
          db.beginSection(LibraryKind.live)
            ..stage([
              GroupRow('g', 'Region'),
              GroupRow('h', 'More'),
              ListingRow(
                '1',
                'One',
                groups: ['g'],
                artwork: refreshed ? '/tall.png' : '/wide.png',
              ),
              ListingRow(
                '2',
                'Two',
                groups: ['g'],
                artwork: 'https://static.example.org/tall.png',
              ),
              ListingRow('3', 'Three', groups: ['g']),
              ListingRow('4', 'Four', groups: ['g'], artwork: '/broken.png'),
              for (var i = 5; i <= 24; i++)
                ListingRow(
                  '$i',
                  'Row $i',
                  groups: ['g'],
                  artwork: i == 5
                      ? '/held.png'
                      : i.isEven
                      ? '/wide.png'
                      : '/tall.png',
                ),
              ListingRow('25', 'Other', groups: ['h'], artwork: '/late.png'),
            ])
            ..commit();
        }

        publish();
        final window = WatchGuideWindow(fixture.schedule(db), now: () => _now)
          ..selectGroup('g');
        addTearDown(window.dispose);
        final back = FocusNode(), manage = FocusNode();
        addTearDown(back.dispose);
        addTearDown(manage.dispose);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcBrowseShell(
              section: GcSymbol.live,
              items: [
                (
                  label: 'Live TV',
                  icon: GcSymbol.live,
                  open: () {},
                  focus: null,
                ),
              ],
              memory: GcBrowseMemory(),
              child: GcGroupsPane(
                title: 'Live TV',
                selected: 'g',
                back: back,
                groups: _Groups(),
                select: window.selectGroup,
                manage: () {},
                manageFocus: manage,
                child: GcGuideViewport(
                  child: ScheduleBrowser(
                    window: window,
                    navigation: ScheduleNavigation(),
                    allowed: (id) =>
                        db.canAccessListing(LibraryKey(LibraryKind.live, id)),
                    onTune: (_, _) => fail('Loading artwork must not tune'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        GcTimeline grid() => tester.widget<GcTimeline>(find.byType(GcTimeline));
        expect(
          grid().rows.every((row) => row.cells.single.unscheduled),
          isTrue,
        );
        final rows = window.visibleRows;
        expect(rows, greaterThan(4));
        expect(grid().rows, hasLength(rows));
        // Row three has no icon. The read-ahead row must never request one.
        expect(transport.requests, rows - 1);
        // Wait for native image decoding, then check the rendered pixels in
        // each label lane. Missing and malformed artwork must stay neutral.
        Future<void> checkPixels(List<(String, String)> expected) async {
          final start = tester.getTopLeft(find.byType(GcTimeline)).dx.round();
          final stride = tester.view.physicalSize.width.toInt();
          final labels = [
            for (final (label, _) in expected) tester.getRect(find.text(label)),
          ];
          expect(labels.map((r) => r.left).toSet(), hasLength(1));
          for (var attempt = 0; attempt < 20; attempt++) {
            final shot = captureImage(tester.element(find.byType(GcApp)));
            final pixels = (await tester.runAsync(() async {
              final image = await shot;
              final bytes = (await image.toByteData())!.buffer.asUint8List();
              image.dispose();
              return bytes;
            }))!;
            String shape(int index) {
              final label = labels[index];
              final xs = <int>{}, ys = <int>{};
              final center = label.center.dy.round();
              var bright = 0, coloured = 0;
              for (var y = center - 18; y < center + 18; y++) {
                for (var x = start; x < label.left; x++) {
                  final p = (y * stride + x) * 4;
                  final contrast = pixels[p] - pixels[p + 2];
                  if (pixels[p + 1] > 120) bright++;
                  if (contrast.abs() < 140) continue;
                  coloured++;
                  if ((contrast > 0 ? 'wide' : 'tall') != expected[index].$2)
                    return 'wrong';
                  xs.add(x);
                  ys.add(y);
                }
              }
              if (xs.isEmpty) return bright > 10 ? 'fallback' : 'blank';
              // Both fixtures have an unpainted ninth in the upper left.
              final coverage = coloured / (xs.length * ys.length);
              if (coverage < 0.80 || coverage > 0.96) return 'wrong alpha';
              final ratio = xs.length / ys.length;
              if ((ratio - 2).abs() < 0.1) return 'wide';
              if ((ratio - 0.5).abs() < 0.1) return 'tall';
              return 'distorted';
            }

            final actual = [for (var i = 0; i < expected.length; i++) shape(i)];
            final wanted = expected.map((e) => e.$2);
            if (actual.join() == wanted.join() || attempt == 19) {
              expect(actual, wanted);
              return;
            }
            await tester.pumpAndSettle();
          }
        }

        const first = [
          ('One', 'wide'),
          ('Two', 'tall'),
          ('Three', 'fallback'),
          ('Four', 'fallback'),
        ];
        await checkPixels(first);
        Future<void> capture(String name) async {
          if (Platform.isLinux)
            await expectLater(
              find.byType(GcApp),
              matchesGoldenFile('goldens/guide_logo_$name.png'),
            );
        }

        await capture(platform);
        tester.view.physicalSize = const Size(420, 800);
        await tester.pumpAndSettle();
        await checkPixels(first);
        expect(grid().rows, hasLength(window.visibleRows));
        tester.view.physicalSize = const Size(768, 800);
        await tester.pumpAndSettle();
        await checkPixels(first);
        if (!tv) await capture('narrow');
        tester.view.physicalSize = normal;
        await tester.pumpAndSettle();
        expect(grid().rows, hasLength(rows));
        expect(requested.where((path) => path == '/broken.png'), hasLength(1));
        for (var i = 0; i < 4; i++) grid().down!();
        await tester.pumpAndSettle();
        expect(find.text('Row 5'), findsOneWidget);
        for (var i = 0; i < 19; i++) grid().down!();
        await tester.pumpAndSettle();
        expect(requested, contains('/held.png'));
        expect(find.text('Row 5'), findsNothing);
        expect(grid().rows, hasLength(rows));
        held.complete(_reply(_wide));
        await tester.pumpAndSettle();
        await checkPixels([
          ('Row 21', 'tall'),
          ('Row 22', 'wide'),
          ('Row 23', 'tall'),
          ('Row 24', 'wide'),
        ]);
        window.selectGroup('h');
        await tester.pumpAndSettle();
        expect(find.text('Other'), findsOneWidget);
        expect(grid().rows.single.logo, isNull);
        db.setProtected(LibraryKey(LibraryKind.live, 'h'), enabled: true);
        expect(requested, contains('/late.png'));
        relocked.complete(_reply(_wide));
        await tester.pumpAndSettle();
        expect(find.text('Other'), findsNothing);
        expect(find.byType(GcTimeline), findsNothing);
        window.selectGroup('g');
        await tester.pumpAndSettle();
        await checkPixels(first);
        publish(refreshed: true);
        await tester.pumpAndSettle();
        await checkPixels([('One', 'tall'), ('Two', 'tall')]);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );
  }
}
