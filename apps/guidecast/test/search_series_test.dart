import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'search_availability_test.dart' show font;

final _now = DateTime.utc(2027, 2, 5, 18);
final _group = LibraryKey(LibraryKind.series, 'g');
const _query = 'CoAst';
const _title = 'Coast stories';

MemoryDatabase _library() {
  final db = MemoryDatabase();
  for (final kind in [LibraryKind.live, LibraryKind.movies]) {
    db.beginSection(kind).commit(success: _now);
  }
  db.beginGuide(GuideSource.provider)
    ..stage([
      GuideStation('a'),
      GuideInterval('a', _now, _now.add(const Duration(hours: 1)), 'News'),
    ])
    ..commit(_now);
  db.beginSection(LibraryKind.series)
    ..stage([
      GroupRow('g', 'Drama'),
      GroupRow('h', 'Archive'),
      ListingRow('1', 'Coast archive', groups: ['h'], summary: 'Saved summary'),
      for (var i = 2; i < 9; i++) ListingRow('$i', 'Coast $i'),
      ListingRow('9', _title, groups: ['g']),
    ])
    ..commit(success: _now);
  db.changeGroup(LibraryKey(LibraryKind.series, 'h'), GroupChange.hide);
  return db;
}

Future<ScriptedPlayer> _search(
  WidgetTester tester,
  bool tv,
  MemoryDatabase db,
  FakeNetworkTransport network,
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
  final player = ScriptedPlayer();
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
  final searchMenu = find.widgetWithText(GcNavigationItem, 'Search');
  await tester.ensureVisible(searchMenu);
  await tester.pumpAndSettle();
  await tester.tap(searchMenu);
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(GcTextField), _query);
  await tester.pumpAndSettle();
  expect(network.requests, 0);
  expect(player.commands, isEmpty);
  return player;
}

NetworkResponse _details({bool empty = false}) => NetworkResponse(
  200,
  NetworkHeaders({}),
  Stream.value(
    utf8.encode(
      jsonEncode({
        'info': {'plot': 'Life beside the lighthouse.'},
        'episodes': {
          if (!empty)
            for (var season = 1; season <= 2; season++)
              '$season': [
                for (var number = 1; number <= 2; number++)
                  {
                    'id': season * 10 + number,
                    'episode_num': number,
                    'title': number == 1 ? 'Departure' : 'Homecoming',
                    'container_extension': 'mp4',
                  },
              ],
        },
      }),
    ),
  ),
);

void _focused(String label) {
  final focus = FocusManager.instance.primaryFocus!.context!;
  expect(
    find.descendant(
      of: find.byWidget(focus.widget),
      matching: find.text(label),
    ),
    findsOneWidget,
    reason: label,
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
    await File('$folder/$name.rgba').writeAsBytes(data!.buffer.asUint8List());
  });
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

    testWidgets(
      '$platform Search loads seasons on selection and returns from play and resume',
      (tester) async {
        final db = _library();
        final pending = Completer<void>();
        final network = FakeNetworkTransport((request, _) async {
          final parameters = request.uri.queryParameters;
          if (parameters['action'] != 'get_series_info' ||
              parameters['series_id'] != '9') {
            throw NetworkFailure.offline;
          }
          await pending.future;
          return _details();
        });
        final player = await _search(tester, tv, db, network);
        final episode = ProgressKey.episode('9', '22');
        final card = find.widgetWithText(GcPosterCard, _title);
        Future<void> key(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key, platform: tv ? 'android' : 'macos');
          await tester.pumpAndSettle();
        }

        // A hidden group's unsaved result still offers local details.
        await tester.tap(find.text('Coast archive'));
        await tester.pumpAndSettle();
        expect(find.text('Saved summary'), findsOneWidget);
        expect(find.text('Add to favourites'), findsOneWidget);
        await back(tester);
        for (var i = 1; i < 9; i++) {
          await key(LogicalKeyboardKey.arrowRight);
        }
        _focused(_title);
        expect(find.text('Coast archive').hitTestable(), findsNothing);
        final position = tester.getTopLeft(card);
        expect(network.requests, 0);
        expect(db.seriesDetails('9', _title), isNull);
        await tester.sendKeyEvent(select, platform: tv ? 'android' : 'macos');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(network.requests, 1);
        expect(find.text('Loading episodes…'), findsOneWidget);
        pending.complete();
        await tester.pumpAndSettle();
        _focused('Season 1');
        expect(find.text('Life beside the lighthouse.'), findsOneWidget);
        expect(find.text('Add to favourites'), findsOneWidget);
        await _capture(tester, '$platform-seasons');
        Future<void> chooseEpisode() async {
          await key(LogicalKeyboardKey.arrowDown);
          _focused('Season 2');
          await key(select);
          _focused('Episode 1 · Departure');
          await key(LogicalKeyboardKey.arrowDown);
          _focused('Episode 2 · Homecoming');
          await key(select);
        }

        await chooseEpisode();
        _focused('Play episode');
        await back(tester);
        _focused('Episode 2 · Homecoming');
        await back(tester);
        _focused('Season 2');
        await back(tester);
        _focused(_title);
        expect(tester.getTopLeft(card), position);
        expect(find.text(_query), findsOneWidget);
        expect(db.progress.read(episode), isNull);
        expect(player.commands, isEmpty);
        await _capture(tester, '$platform-search-back');

        await tester.tap(card);
        await tester.pumpAndSettle();
        _focused('Season 1');
        expect(network.requests, 1);
        await chooseEpisode();
        _focused('Play episode');
        expect(player.commands, isEmpty);
        await key(select);
        expect(player.commands, ['open']);
        const offset = Duration(seconds: 73);
        player.advance(offset);
        await tester.pumpAndSettle();
        await back(tester);
        if (player.commands.last != 'stop') await back(tester);
        expect(player.commands, ['open', 'stop']);
        expect(db.progress.read(episode)?.position, offset);
        _focused('Episode 2 · Homecoming');
        await back(tester);
        await back(tester);
        _focused(_title);
        await key(select);
        await chooseEpisode();
        _focused('Resume from 01:13');
        expect(find.text('Start over'), findsOneWidget);
        expect(player.commands, ['open', 'stop']);
        expect(db.progress.read(episode)?.position, offset);
        await _capture(tester, '$platform-resume');
        await key(select);
        expect(player.seeks, [offset]);
        expect(player.commands, ['open', 'stop', 'open']);
        expect(network.requests, 1);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );
    testWidgets(
      '$platform Search retries offline details and suppresses late locked episodes',
      (tester) async {
        final db = _library();
        final pending = Completer<void>();
        final network = FakeNetworkTransport((_, attempt) async {
          if (attempt == 1) throw NetworkFailure.offline;
          if (attempt == 2) return _details();
          if (attempt == 3) return _details(empty: true);
          await pending.future;
          return _details();
        });
        final player = await _search(tester, tv, db, network);
        await tester.tap(find.text('Coast 2'));
        await tester.pumpAndSettle();
        expect(find.text('Couldn’t load episodes.'), findsOneWidget);
        _focused('Retry episodes');
        await tester.sendKeyEvent(select);
        await tester.pumpAndSettle();
        _focused('Season 1');
        expect(find.text('Retry episodes'), findsNothing);
        await back(tester);
        _focused('Coast 2');
        await tester.tap(find.text('Coast 3'));
        await tester.pumpAndSettle();
        expect(find.text('No episodes available.'), findsOneWidget);
        expect(find.text('Retry episodes'), findsNothing);
        await back(tester);
        _focused('Coast 3');

        await tester.enterText(find.byType(GcTextField), 'stories');
        await tester.pumpAndSettle();
        expect(network.requests, 3);
        final card = find.widgetWithText(GcPosterCard, _title);
        await tester.tap(card);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(network.requests, 4);
        expect(find.text('Loading episodes…'), findsOneWidget);
        db.setProtected(_group, enabled: true);
        pending.complete();
        await tester.pumpAndSettle();
        expect(find.text(_title, skipOffstage: false), findsNothing);
        expect(find.text('Season 1'), findsNothing);
        expect(find.text('Life beside the lighthouse.'), findsNothing);
        db.unlockGroup(_group);
        await tester.pumpAndSettle();
        expect(db.seriesDetails('9', _title), isNull);
        expect(player.commands, isEmpty);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        await tester.pumpAndSettle();
      },
    );
  }
}
