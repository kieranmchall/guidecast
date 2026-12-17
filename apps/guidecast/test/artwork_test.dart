import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size, Scrollable, Offset;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

Future<ByteData> font(String name) async {
  final file = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
  );
  return ByteData.sublistView(await file.readAsBytes());
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await (FontLoader('Roboto')
          ..addFont(font('Roboto-Regular.ttf'))
          ..addFont(font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(font('MaterialIcons-Regular.otf'))).load();
  });

  // Lossless synthetic cards with different palette and a contrasting ring.
  final coral = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAADAAAABICAIAAAA/EeF8AAAAuklEQVR42u3Yyw2EMAxFUbdFJVM6ElWwmT1UAP7JPNCVsgRzZEeJjW2/RWoZIECAACXXf18fBp2C6zUHuqVUWFahtDyZByU+kHjFoqErJW4DFfdpKEIAVD8XekD19ITi2Ex6/KFsJj3+aDaWHmdAQJ8C9e5oZ0xKBmgEJHRSy91lire9XD+k2DHK9dSKU4fiXKY4uYrO9qJ/P/hhBQgQIECA3gIKNRv1hoSSUTJKRskAAQIECBAgQLV1AIEegJ+PWXUmAAAAAElFTkSuQmCC',
  );
  final blue = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAADAAAABICAIAAAA/EeF8AAAAuklEQVR42u3Yyw2EMAxFUfdDU1MrTdAGm9lDBeCfzANdKUswR3aU2NjyW6WWAQIECFBy/fftYdApuF5zoFtKhWUVSsuTeVDiA4lXLBq6UuI2UHGfhiIEQPVzoQdUT08ojs2kxx/KZtLjj2Zj6XEGBPQpUO+OdsakZIBGQEIntdxdpnjby/VDih2jXE+tOHUozmWKk6vobC/694MfVoAAAQIE6C2gULNRb0goGSWjZJQMECBAgAABAlRbBwF9F/2OWDfBAAAAAElFTkSuQmCC',
  );
  final saved = DateTime.utc(2026, 12, 17, 12);
  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform saved and refreshed cards decode on the correct tiles',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final dir = Directory.systemTemp.createTempSync('posters_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final path = '${dir.path}/saved.sqlite';
        final account = VaultAccount.generate();
        final vault = FakeVaultStore();
        final handle = vault.open(account);
        await handle.replace(
          ProviderCredentials(
            'https://provider.invalid/base',
            'fixture-user',
            'fixture-pass',
          ),
        );
        final initial = openLocalDatabase(path);
        initial.beginSection(LibraryKind.live)
          ..stage([ListingRow('1', 'Station')])
          ..commit(success: saved);
        initial.beginGuide(GuideSource.provider)
          ..stage([
            GuideStation('a'),
            GuideInterval(
              'a',
              saved,
              saved.add(const Duration(hours: 1)),
              'Programme',
            ),
          ])
          ..commit(saved);
        // Existing library with retained static references and a previously
        // discarded relative path. Keep this database through normal refresh.
        for (final family in [LibraryKind.movies, LibraryKind.series]) {
          initial.beginSection(family)
            ..stage([
              GroupRow('1', 'Highlights'),
              ListingRow(
                '1',
                'Item 1',
                groups: ['1'],
                artwork: 'https://static.example.org/art/one.png',
              ),
              GroupRow('2', 'Archive'),
              for (var i = 2; i <= 12; i++)
                ListingRow(
                  '$i',
                  'Item $i',
                  groups: [i.isOdd ? '1' : '2'],
                  artwork: i.isOdd
                      ? 'https://static.example.org/art/one.png'
                      : null,
                ),
            ])
            ..commit(success: saved);
        }
        initial.close();
        var external = 0, relative = 0, unsafe = 0;
        bool simulateOldPolicy = true;
        final policy = OriginPolicy();
        NetworkClient create(OriginPolicy policy) => ScopedNetworkClient(
          FakeNetworkTransport((request, _) {
            final target = request.uri;
            NetworkResponse ok(List<int> data) =>
                NetworkResponse(200, NetworkHeaders({}), Stream.value(data));
            NetworkResponse json(Object payload) =>
                ok(utf8.encode(jsonEncode(payload)));
            final action = target.queryParameters['action'];
            if (action != null) {
              if (action.endsWith('_categories'))
                return json([
                  {'category_id': 1, 'category_name': 'Highlights'},
                  {'category_id': 2, 'category_name': 'Archive'},
                ]);
              if (action == 'get_vod_info')
                return json({
                  'info': {'plot': 'A short journey.'},
                });
              if (action == 'get_series_info')
                return json({
                  'info': {'plot': 'An expedition.'},
                  'episodes': {
                    '1': [
                      {
                        'id': 1,
                        'episode_num': 1,
                        'title': 'Journey',
                        'container_extension': 'mp4',
                      },
                    ],
                  },
                });
              final film = action == 'get_vod_streams';
              return json([
                for (int i = 1; i <= 160; i++)
                  {
                    (film ? 'stream_id' : 'series_id'): i,
                    'name': 'Item $i',
                    'category_id': i.isOdd ? 1 : 2,
                    (film ? 'stream_icon' : 'cover'): switch (i) {
                      1 => 'https://static.example.org/art/one.png',
                      2 => 'art/two.png',
                      3 => '/bad.png',
                      4 => null,
                      5 => '/missing.png',
                      _ =>
                        i.isOdd
                            ? '/art/one.png'
                            : 'https://provider.invalid/art/two.png',
                    },
                  },
              ]);
            }
            if (target.host == 'static.example.org') {
              if (simulateOldPolicy) throw NetworkFailure.refused;
              external++;
              if (!request.publicArtwork ||
                  request.allowRedirects ||
                  request.headers.isNotEmpty ||
                  target.hasQuery)
                unsafe++;
              return ok(coral);
            }
            if (target.path == '/base/art/two.png') relative++;
            if (target.path == '/bad.png') return ok([1, 2, 3]);
            if (target.path == '/missing.png')
              return NetworkResponse(
                404,
                NetworkHeaders({}),
                const Stream.empty(),
              );
            return ok(target.path.endsWith('one.png') ? coral : blue);
          }),
          policy,
          NetworkLimits(maxRetries: 0),
        );
        Future<void> launch() async {
          await tester.pumpWidget(
            GcApp(
              tv: tv,
              home: SignedInLibrary(
                video: (_) => const GcStatus(message: 'Picture'),
                now: () => saved,
                openSession: () => GuidecastSession(
                  policy,
                  account: account,
                  databasePath: path,
                  openVault: vault.open,
                  createPlayer: (_) => ScriptedPlayer(),
                  connect: create,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Movies').first);
          await tester.pumpAndSettle();
        }

        Future<void> close() async {
          await tester.pumpWidget(
            const GcApp(home: GcStatus(message: 'Closed')),
          );
          await tester.pumpAndSettle();
        }

        Future<void> capture(String name) async {
          if (Platform.isLinux)
            await expectLater(
              find.byType(GcApp),
              matchesGoldenFile('goldens/artwork_${platform}_$name.png'),
            );
        }

        Future<void> verifyCard(String label, List<int> expected) async {
          final target = tester.getCenter(find.text(label));
          final width = tester.view.physicalSize.width.toInt();
          final offset =
              (width * (target.dy.round() - 60) + target.dx.round()) * 4;
          for (var attempt = 0; attempt < 30; attempt++) {
            await tester.pumpAndSettle();
            final shot = captureImage(tester.element(find.byType(GcApp)));
            final rgb = await tester.runAsync(() async {
              final image = await shot;
              final bytes = (await image.toByteData())!.buffer.asUint8List();
              image.dispose();
              return bytes.sublist(offset, offset + 3);
            });
            if (rgb != null && rgb.join(',') == expected.join(',')) return;
            if (attempt == 29) expect(rgb, expected);
          }
        }

        const red = [218, 87, 57], navy = [43, 96, 194];
        await launch();
        await capture('before');
        await close();
        simulateOldPolicy = false;
        await launch();
        await verifyCard('Item 1', red);
        expect(external, greaterThan(0));
        await close();
        await tester.runAsync(() async {
          final db = openLocalDatabase(path);
          final network = create(policy);
          try {
            final repo = XtreamCatalogue(db, network, handle, now: () => saved);
            for (final shelf in [Shelf.movies, Shelf.series]) {
              await repo.importSection(shelf).drain<void>();
            }
          } finally {
            network.close();
            db.close();
          }
        });
        handle.close();
        await launch();
        for (final shelf in ['Movies', 'Series']) {
          if (shelf == 'Series') {
            await tester.tap(find.byTooltip(shelf));
            await tester.pumpAndSettle();
          }
          await verifyCard('Item 1', red);
          await verifyCard('Item 2', navy);
          await capture(shelf);
          final count = external;
          for (final key in [
            LogicalKeyboardKey.arrowRight,
            LogicalKeyboardKey.arrowLeft,
          ]) {
            await tester.sendKeyEvent(key);
            await tester.pumpAndSettle();
          }
          expect(external, count);
          await tester.tap(find.text('Item 1'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Close'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Close'));
          await tester.pumpAndSettle();
          await verifyCard('Item 1', red);
          final scroll = find
              .descendant(
                of: find.byType(GcCollection),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.scrollUntilVisible(
            find.text('Item 150'),
            420,
            maxScrolls: 60,
            scrollable: scroll,
          );
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text('Item 1'),
            -420,
            maxScrolls: 60,
            scrollable: scroll,
          );
          await tester.pumpAndSettle();
          await tester.drag(scroll, const Offset(0, 550));
          await tester.pumpAndSettle();
          await verifyCard('Item 1', red);
          await tester.tap(find.text('Archive'));
          await tester.pumpAndSettle();
          expect(find.text('Item 1'), findsNothing);
          await verifyCard('Item 2', navy);
        }
        expect(unsafe, 0);
        expect(relative, greaterThan(0));
        await close();
      },
    );
  }
}
