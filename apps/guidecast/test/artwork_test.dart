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
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show FocusNode, Offset, Scrollable, Size, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:guidecast/local_poster.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'poster_fixture.dart';

Future<ByteData> font(String name) async {
  final file = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
  );
  return ByteData.sublistView(await file.readAsBytes());
}

// Insert an uncompressed PNG text chunk before IEND. This preserves the
// original pixels and makes the valid image exceed the encoded byte limit.
Uint8List _oversized(Uint8List png) {
  final chunk = ascii.encode('tEXtNote\x00' + 'x' * (512 * 1024));
  final length = ByteData(4)..setUint32(0, chunk.length - 4);
  // The gzip footer holds the same CRC-32, in little-endian order.
  final compressed = gzip.encode(chunk);
  final crc = compressed.sublist(compressed.length - 8, compressed.length - 4);
  return Uint8List.fromList([
    ...png.take(png.length - 12),
    ...length.buffer.asUint8List(),
    ...chunk,
    ...crc.reversed,
    ...png.skip(png.length - 12),
  ]);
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
        const movie = 'https://image.tmdb.org/t/p/original/Film.png';
        const series = 'https://image.tmdb.org/t/p/w780/Show.png';
        const control = 'https://static.example.org/art/one.png';
        for (final family in [LibraryKind.movies, LibraryKind.series]) {
          initial.beginSection(family)
            ..stage([
              GroupRow('1', 'Highlights'),
              ListingRow(
                '1',
                'Item 1',
                groups: ['1'],
                artwork: family == LibraryKind.movies ? movie : control,
              ),
              GroupRow('2', 'Archive'),
              for (var i = 2; i <= 12; i++)
                ListingRow(
                  '$i',
                  'Item $i',
                  groups: [i.isOdd ? '1' : '2'],
                  added: i > 2 ? '2026-01-01' : null,
                  artwork: i == 2 && family == LibraryKind.series
                      ? series
                      : i.isOdd
                      ? control
                      : null,
                ),
            ])
            ..commit(success: saved);
        }
        initial.close();
        var external = 0, relative = 0, unsafe = 0;
        final large = {
          'Film.png': _oversized(coral),
          'Show.png': _oversized(blue),
        };
        final originals = <String>{}, thumbnails = <String>{};
        var largeSeriesRequests = 0;
        bool unavailable = true;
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
                      1 => film ? movie : control,
                      2 => film ? 'art/two.png' : series,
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
            if (target.host == 'static.example.org' ||
                target.host == 'image.tmdb.org') {
              if (!request.publicArtwork ||
                  request.allowRedirects ||
                  request.headers.isNotEmpty ||
                  target.hasQuery)
                unsafe++;
              if (target.host == 'image.tmdb.org') {
                final key = target.pathSegments.last;
                final image = key == 'Film.png' ? coral : blue;
                if (target.path.startsWith('/t/p/original/') ||
                    target.path.startsWith('/t/p/w780/')) {
                  originals.add(key);
                  return ok(large[key]!);
                }
                if (unavailable)
                  return NetworkResponse(
                    404,
                    NetworkHeaders({}),
                    const Stream.empty(),
                  );
                // A saved large width and a valid but oversized first
                // thumbnail. Only the narrower rendition can be displayed.
                if (target.path == '/t/p/w500/Show.png') {
                  largeSeriesRequests++;
                  return ok(large[key]!);
                }
                thumbnails.add(target.path);
                return ok(image);
              }
              if (unavailable) throw NetworkFailure.refused;
              external++;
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
        }

        Future<void> openMovies() async {
          final movies = find.text('Movies').first;
          await tester.ensureVisible(movies);
          await tester.pumpAndSettle();
          await tester.tap(movies);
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

        Future<void> verifyCard(
          String label,
          List<int> expected, {
          Finder? inRow,
          String? evidence,
        }) async {
          final title = find.text(label);
          final target = tester.getCenter(
            inRow == null ? title : find.descendant(of: inRow, matching: title),
          );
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
              final sample = bytes.sublist(offset, offset + 3);
              final dir = Platform.environment['GUIDECAST_EVIDENCE'];
              if (dir != null &&
                  evidence != null &&
                  sample.join(',') == expected.join(',')) {
                await File('$dir/$platform-$evidence.rgba.gz')
                    .writeAsBytes(gzip.encode(bytes));
              }
              return sample;
            });
            if (rgb != null && rgb.join(',') == expected.join(',')) return;
            if (attempt == 29) expect(rgb, expected);
          }
        }

        const red = [218, 87, 57], navy = [43, 96, 194];
        // Prove the oversized fixtures decode in the same component without
        // going through the download limit.
        final fallback = FocusNode();
        addTearDown(fallback.dispose);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Originals',
              body: GcShelf(
                title: 'Controls',
                fallback: fallback,
                children: [
                  for (final entry in large.entries)
                    GcPosterCard(
                      label: entry.key,
                      artworkKey: ValueKey(entry.key),
                      poster: LocalPoster(
                        null,
                        (_) async => PosterResult.loaded(
                          PosterStage.original,
                          entry.value,
                        ),
                      ),
                      onPressed: () {},
                    ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await verifyCard('Film.png', red);
        await verifyCard('Show.png', navy);
        await close();

        // Missing thumbnails leave oversized originals as placeholders.
        // Reopen the same SQLite file without importing.
        await launch();
        await openMovies();
        await capture('before');
        await tester.tap(find.byTooltip('Series'));
        await tester.pumpAndSettle();
        expect(originals, {'Film.png', 'Show.png'});
        await close();
        originals.clear();
        unavailable = false;
        await launch();
        for (final (shelf, label, colour) in [
          ('movies', 'Item 1', red),
          ('series', 'Item 2', navy),
        ]) {
          final row = find.widgetWithText(GcResultRow, 'Recently added $shelf');
          await tester.ensureVisible(row);
          await tester.pumpAndSettle();
          await verifyCard(label, colour, inRow: row, evidence: 'home-$shelf');
        }
        await openMovies();
        await verifyCard('Item 1', red);
        expect(thumbnails, {'/t/p/w500/Film.png', '/t/p/w342/Show.png'});
        expect(largeSeriesRequests, 1);
        expect(external, greaterThan(0));
        await close();
        await tester.runAsync(() async {
          final db = openLocalDatabase(path);
          final network = create(policy);
          try {
            final repo = XtreamCatalogue(db, network, handle, now: () => saved);
            for (final shelf in [Shelf.movies, Shelf.series]) {
              await repo.importSection(shelf).drain<void>();
              final film = shelf == Shelf.movies;
              final kind = film ? LibraryKind.movies : LibraryKind.series;
              final row = db.search.listing(LibraryKey(kind, film ? '1' : '2'));
              expect(row?.artwork, film ? movie : series);
            }
          } finally {
            network.close();
            db.close();
          }
        });
        handle.close();
        thumbnails.clear();
        largeSeriesRequests = 0;
        await launch();
        await openMovies();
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
          final recovered = shelf == 'Movies' ? 'Item 1' : 'Item 2';
          final colour = shelf == 'Movies' ? red : navy;
          await tester.tap(find.text(recovered));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Add to favourites'));
          await tester.pumpAndSettle();
          expect(find.text('Remove from favourites'), findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          await verifyCard(recovered, colour);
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
          await verifyCard('Item 2', navy);
          await tester.tap(find.text('Archive'));
          await tester.pumpAndSettle();
          expect(find.text('Item 1'), findsNothing);
          await verifyCard('Item 2', navy);
          await tester.tap(find.text('Favourites'));
          await tester.pumpAndSettle();
          expect(find.text('Item 3'), findsNothing);
          await verifyCard(recovered, colour, evidence: 'favourites-$shelf');
        }
        // Search uses the same signed-in poster source for both families.
        await tester.tap(find.byTooltip('Search'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(GcTextField), 'Item');
        // The signed-in SQLite query runs in its own isolate. Advance real
        // I/O as well as the widget clock before checking rendered rows.
        for (
          var step = 0;
          step < 50 && find.byType(GcResultRow).evaluate().isEmpty;
          step++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(find.byType(GcResultRow), findsNWidgets(2));
        for (final label in ['Movies', 'Series']) {
          final row = find.widgetWithText(GcResultRow, label);
          await tester.ensureVisible(row);
          await tester.pumpAndSettle();
          final title = find.descendant(of: row, matching: find.text('Item 1'));
          await tester.ensureVisible(title);
          await tester.pumpAndSettle();
          await verifyCard('Item 1', red, inRow: row);
          await verifyCard(
            'Item 2',
            navy,
            inRow: row,
            evidence: 'search-$label',
          );
        }
        expect(thumbnails, {'/t/p/w500/Film.png', '/t/p/w342/Show.png'});
        expect(largeSeriesRequests, 1);
        expect(originals, isEmpty);
        expect(unsafe, 0);
        expect(relative, greaterThan(0));
        await close();
      },
    );
    testWidgets('$platform delayed posters settle after reversal', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      final db = MemoryDatabase();
      db.beginGuide(GuideSource.provider)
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
      db.beginSection(LibraryKind.live)
        ..stage([ListingRow('1', 'Station')])
        ..commit(success: saved);
      for (final kind in [LibraryKind.movies, LibraryKind.series]) {
        db.beginSection(kind)
          ..stage([
            GroupRow('1', 'Collection'),
            for (var i = 1; i <= 200; i++)
              ListingRow(
                '$i',
                'Card $i',
                groups: ['1'],
                artwork: '/covers-${kind.name}/$i.png',
              ),
          ])
          ..commit(success: saved);
      }
      final account = VaultAccount.generate();
      final vault = FakeVaultStore();
      final handle = vault.open(account);
      await handle.replace(
        ProviderCredentials(
          'https://provider.invalid',
          'fixture-user',
          'fixture-pass',
        ),
      );
      handle.close();
      final pending = <Completer<void>>[];
      final requests = <int>[];
      final transport = FakeNetworkTransport((request, _) async {
        final path = request.uri.pathSegments;
        final id = int.parse(path.last.split('.').first);
        requests.add(id);
        final gate = Completer<void>();
        pending.add(gate);
        await gate.future;
        // The same numeric id has a different picture on each shelf.
        final warm = (path.first == 'covers-movies') == id.isOdd;
        return NetworkResponse(
          200,
          NetworkHeaders({}),
          Stream.value(warm ? coral : blue),
        );
      });
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: SignedInLibrary(
            video: (_) => const GcStatus(message: 'Picture'),
            now: () => saved,
            openSession: () => GuidecastSession(
              OriginPolicy(),
              account: account,
              databasePath: 'unused',
              openDatabase: (_) => db,
              openVault: vault.open,
              createPlayer: (_) => ScriptedPlayer(),
              connect: (policy) => ScopedNetworkClient(
                transport,
                policy,
                NetworkLimits(maxRetries: 0),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> drain() async {
        // Release each batch in reverse order, including the stale requests.
        for (var round = 0; round < 20 && pending.isNotEmpty; round++) {
          final batch = pending.toList();
          pending.clear();
          for (final gate in batch.reversed) {
            gate.complete();
          }
          await tester.pumpAndSettle();
        }
        expect(pending, isEmpty);
      }

      Future<List<int>> check(String shelf) async {
        final width = tester.view.physicalSize.width.toInt();
        final samples = <int, int>{};
        for (var i = 1; i <= 200; i++) {
          final text = find.text('Card $i').hitTestable();
          if (text.evaluate().isEmpty) continue;
          final point = tester.getCenter(text);
          if (point.dy > 130) {
            samples[i] =
                (width * (point.dy.round() - 60) + point.dx.round()) * 4;
          }
        }
        expect(samples.length, greaterThanOrEqualTo(2));
        for (var attempt = 0; attempt < 30; attempt++) {
          await tester.pumpAndSettle();
          final shot = captureImage(tester.element(find.byType(GcApp)));
          final wrong = await tester.runAsync(() async {
            final image = await shot;
            final bytes = (await image.toByteData())!.buffer.asUint8List();
            image.dispose();
            return [
              for (final e in samples.entries)
                if (bytes.sublist(e.value, e.value + 3).join(',') !=
                    ((shelf == 'Movies') == e.key.isOdd
                        ? '218,87,57'
                        : '43,96,194'))
                  e.key,
            ];
          });
          if (wrong != null && wrong.isEmpty) return samples.keys.toList();
          if (attempt == 29) expect(wrong, isEmpty);
        }
        fail('No poster frame');
      }

      for (final shelf in ['Movies', 'Series']) {
        if (shelf == 'Movies') {
          await tester.tap(find.text(shelf).first);
        } else {
          await tester.tap(find.byTooltip(shelf));
        }
        await tester.pumpAndSettle();
        final scroll = find
            .descendant(
              of: find.byType(GcCollection),
              matching: find.byType(Scrollable),
            )
            .first;
        expect(pending, isNotEmpty);
        final aborted = transport.aborts;
        for (var step = 0; step < 9; step++) {
          await tester.drag(scroll, Offset(0, step < 6 ? -610 : 610));
          await tester.pumpAndSettle();
        }
        expect(transport.aborts, greaterThan(aborted));
        await drain();
        final visible = await check(shelf);
        expect(visible.first, greaterThan(1));
        requests.clear();
        // Revisit the same cards from a populated cache with no new fetch
        // required for warm images. Settle each slow movement independently.
        for (final amount in [-400.0, 400.0]) {
          await tester.drag(scroll, Offset(0, amount));
          await tester.pumpAndSettle();
          await drain();
          final after = await check(shelf);
          if (amount > 0) expect(after, visible);
        }
        expect(requests.where(visible.contains), isEmpty);
      }
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      await tester.pumpAndSettle();
    });
  }
}
