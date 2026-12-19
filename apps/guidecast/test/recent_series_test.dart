import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Size, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:library_domain/home.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final _now = DateTime.utc(2027, 2, 5, 18);
final _series = LibraryKey(LibraryKind.series, '1');
final _pilot = ProgressKey.episode('1', '7');
const _title = 'Mountain rescue';

MemoryDatabase _catalogue({required bool watched, required bool favourite}) {
  final db = MemoryDatabase();
  db.beginSection(LibraryKind.movies).commit(success: _now);
  db.beginSection(LibraryKind.live).commit(success: _now);
  db.beginGuide(GuideSource.provider)
    ..stage([
      GuideStation('a'),
      GuideInterval('a', _now, _now.add(const Duration(hours: 1)), 'News'),
    ])
    ..commit(_now);

  if (watched) {
    // Republishing a renamed series evicts details while keeping history.
    db.beginSection(LibraryKind.series)
      ..stage([ListingRow('1', 'Original title')])
      ..commit(success: _now);
    db.cacheEpisodes('1', 'Original title', [
      EpisodeRow('7', 'The call', format: 'mp4', season: 1, number: 1),
    ]);
    db.progress.markWatched(_pilot, _now);
  }
  db.beginSection(LibraryKind.series)
    ..stage([
      GroupRow('g', 'Drama'),
      ListingRow('1', _title, groups: ['g']),
      ListingRow('2', 'Next series'),
    ])
    ..commit(success: _now);
  if (favourite) db.save(_series, enabled: true);
  return db;
}

Future<void> _openHome(
  WidgetTester tester,
  bool tv,
  MemoryDatabase db,
  FakeNetworkTransport network,
  ScriptedPlayer player,
) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = tv ? const Size(1280, 720) : const Size(1024, 768);
  addTearDown(tester.view.reset);
  final vault = FakeVaultStore(), account = VaultAccount.generate();
  final handle = vault.open(account);
  await handle.replace(
    ProviderCredentials('https://fixture.invalid', 'test', 'synthetic'),
  );
  handle.close();
  await tester.pumpWidget(
    GcApp(
      tv: tv,
      home: SignedInLibrary(
        now: () => _now,
        video: (_) => const GcStatus(message: 'Synthetic picture'),
        openSession: () => GuidecastSession(
          OriginPolicy(),
          account: account,
          databasePath: 'unused',
          openDatabase: (_) => db,
          createPlayer: (_) => player,
          openVault: vault.open,
          connect: (policy) => ScopedNetworkClient(
            network,
            policy,
            NetworkLimits(maxRetries: 0),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(network.requests, 0);
  expect(db.seriesDetails('1', _title), isNull);
}

NetworkResponse _episodes({bool empty = false}) => NetworkResponse(
  200,
  NetworkHeaders({}),
  Stream.value(
    utf8.encode(
      jsonEncode({
        'info': {'plot': 'A storm in the mountains.'},
        'episodes': {
          if (!empty)
            '1': [
              {
                'id': 7,
                'episode_num': 1,
                'title': 'The call',
                'container_extension': 'mp4',
              },
            ],
        },
      }),
    ),
  ),
);

Finder get _recent => find.descendant(
  of: find.byKey(const ValueKey(HomeShelf.newSeries)),
  matching: find.text(_title),
);

void _expectFocus(Finder target) {
  final focus = FocusManager.instance.primaryFocus!.context!;
  expect(
    find.descendant(of: find.byWidget(focus.widget), matching: target),
    findsOneWidget,
  );
}

Future<void> _capture(WidgetTester tester, String name) async {
  final folder = Platform.environment['GUIDECAST_EVIDENCE'];
  if (folder == null) return;
  final pending = captureImage(tester.element(find.byType(GcApp)));
  await tester.runAsync(() async {
    final image = await pending;
    final data = await image.toByteData();
    image.dispose();
    await File('$folder/$name.rgba.gz')
        .writeAsBytes(gzip.encode(data!.buffer.asUint8List()));
  });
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

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    final select = tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter;
    Future<void> back(WidgetTester tester) async {
      if (tv) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      }
      await tester.pumpAndSettle();
    }

    for (final watched in [false, true]) {
      for (final favourite in [false, true]) {
        testWidgets(
          '$platform Recently added series loads on selection, watched=$watched favourite=$favourite',
          (tester) async {
            final db = _catalogue(watched: watched, favourite: favourite);
            final player = ScriptedPlayer();
            final pending = Completer<void>();
            final network = FakeNetworkTransport((request, _) async {
              final parameters = request.uri.queryParameters;
              if (parameters['action'] != 'get_series_info' ||
                  parameters['series_id'] != '1') {
                throw NetworkFailure.offline;
              }
              await pending.future;
              return _episodes();
            });
            await _openHome(tester, tv, db, network, player);
            await tester.ensureVisible(_recent);
            await tester.pumpAndSettle();
            final position = tester.getCenter(_recent);
            await tester.tap(_recent);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
            expect(network.requests, 1);
            expect(find.text('Loading episodes…'), findsOneWidget);
            expect(find.text('Season 1'), findsNothing);
            if (!watched && !favourite)
              await _capture(tester, '$platform-loading');
            pending.complete();
            await tester.pumpAndSettle();
            _expectFocus(find.text('Season 1'));
            expect(find.text('A storm in the mountains.'), findsOneWidget);
            expect(
              find.text(
                favourite ? 'Remove from favourites' : 'Add to favourites',
              ),
              findsOneWidget,
            );
            if (!watched && !favourite)
              await _capture(tester, '$platform-seasons');
            await tester.sendKeyEvent(select);
            await tester.pumpAndSettle();
            _expectFocus(find.text('Episode 1 · The call'));
            await tester.sendKeyEvent(select);
            await tester.pumpAndSettle();
            _expectFocus(find.text('Play episode'));
            expect(
              find.text(watched ? 'Mark unwatched' : 'Mark watched'),
              findsOneWidget,
            );
            if (!watched && !favourite)
              await _capture(tester, '$platform-episode');
            await back(tester);
            await back(tester);
            await back(tester);
            _expectFocus(_recent);
            expect(tester.getCenter(_recent), position);
            if (!watched && !favourite)
              await _capture(tester, '$platform-back');
            // Reopening from the same card can use the newly cached details.
            await tester.sendKeyEvent(select);
            await tester.pumpAndSettle();
            _expectFocus(find.text('Season 1'));
            await back(tester);
            expect(network.requests, 1);
            expect(db.isSaved(_series), favourite);
            expect(db.progress.read(_pilot)?.updated, watched ? _now : null);
            expect(player.commands, isEmpty);
            await tester.pumpWidget(
              const GcApp(home: GcStatus(message: 'Closed')),
            );
            await tester.pumpAndSettle();
          },
        );
      }
    }

    testWidgets(
      '$platform Recently added series distinguishes offline, recovered and empty',
      (tester) async {
        final db = _catalogue(watched: false, favourite: false);
        final network = FakeNetworkTransport((request, attempt) {
          if (attempt == 1) throw NetworkFailure.offline;
          return _episodes(
            empty: request.uri.queryParameters['series_id'] == '2',
          );
        });
        final player = ScriptedPlayer();
        await _openHome(tester, tv, db, network, player);
        await tester.ensureVisible(_recent);
        await tester.tap(_recent);
        await tester.pumpAndSettle();
        expect(find.text('Couldn’t load episodes.'), findsOneWidget);
        _expectFocus(find.text('Retry episodes'));
        await _capture(tester, '$platform-retry');
        await tester.sendKeyEvent(select);
        await tester.pumpAndSettle();
        _expectFocus(find.text('Season 1'));
        expect(find.text('Retry episodes'), findsNothing);
        expect(network.requests, 2);
        await back(tester);
        _expectFocus(_recent);

        final other = find.text('Next series');
        await tester.ensureVisible(other);
        await tester.pumpAndSettle();
        await tester.tap(other);
        await tester.pumpAndSettle();
        expect(find.text('No episodes available.'), findsOneWidget);
        expect(find.text('Retry episodes'), findsNothing);
        expect(network.requests, 3);
        await back(tester);
        _expectFocus(other);
        expect(player.commands, isEmpty);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      '$platform relock hides a pending series and discards its late episodes',
      (tester) async {
        final db = _catalogue(watched: false, favourite: false);
        final pending = Completer<void>();
        final network = FakeNetworkTransport((_, _) async {
          await pending.future;
          return _episodes();
        });
        final player = ScriptedPlayer();
        await _openHome(tester, tv, db, network, player);
        await tester.ensureVisible(_recent);
        await tester.tap(_recent);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(network.requests, 1);
        final group = LibraryKey(LibraryKind.series, 'g');
        db.setProtected(group, enabled: true);
        pending.complete();
        await tester.pumpAndSettle();
        expect(find.text(_title, skipOffstage: false), findsNothing);
        expect(find.text('Season 1'), findsNothing);
        db.unlockGroup(group);
        await tester.pumpAndSettle();
        expect(db.seriesDetails('1', _title), isNull);
        expect(player.commands, isEmpty);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );
  }
}
