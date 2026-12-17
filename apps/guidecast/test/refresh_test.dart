import 'dart:convert';
import 'dart:io';

import 'package:catalogue_application/catalogue_application.dart';
import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_testing/database_testing.dart';
import 'package:guidecast/guidecast.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  for (final sqlite in [false, true]) {
    test(
      'interrupt, recover, rename, remove and restore during a live tune with sqlite=$sqlite',
      () async {
        final home = Directory.systemTemp.createTempSync('refresh');
        addTearDown(() => home.deleteSync(recursive: true));
        final account = VaultAccount.generate();
        final vault = FakeVaultStore();
        final writer = vault.open(account);
        await writer.replace(
          ProviderCredentials(
            'https://provider.invalid',
            'synthetic-user',
            'synthetic-password',
          ),
        );
        writer.close();
        final yesterday = DateTime.utc(2026, 5, 10);
        var now = yesterday;
        var mode = 'initial';
        Stream<List<int>> bytes(String action) async* {
          final broken = mode == 'broken';
          if (action.endsWith('_categories')) {
            yield utf8.encode('[{"category_id":7,"category_name":"Featured"}]');
            return;
          }
          final payload = switch (action) {
            'get_live_streams' when broken =>
              '[{"stream_id":"9","name":"Partial"}',
            'get_live_streams' when mode == 'initial' =>
              '[{"stream_id":9,"name":"News"},{"stream_id":2,"name":"World"}]',
            'get_live_streams' => '[{"stream_id":2,"name":"World"},{"stream_id":"9","name":"Headlines"}]',
            'get_vod_streams' when broken => '[]',
            'get_vod_streams' when mode == 'remove' =>
              '[{"stream_id":2,"name":"Other"}]',
            'get_vod_streams' => '[{"stream_id":9,"name":"Film"}]',
            'get_series' when broken => '[{"series_id":4,"name":"First"},{"series_id":"4","name":"Duplicate"}]',
            'get_series' => '[{"series_id":9,"name":"Show"}]',
            _ => throw StateError('Unexpected action'),
          };
          yield utf8.encode(payload);
          if (broken && action == 'get_live_streams')
            throw NetworkFailure.interrupted;
        }

        final network = FakeNetworkTransport(
          (req, _) => NetworkResponse(
            200,
            NetworkHeaders({}),
            bytes(req.uri.queryParameters['action']!),
          ),
        );
        final player = ScriptedPlayer();
        final path = '${home.path}/library.sqlite';
        final session = GuidecastSession(
          OriginPolicy(),
          account: account,
          databasePath: path,
          openDatabase: sqlite ? openLocalDatabase : (_) => MemoryDatabase(),
          connect: (policy) => ScopedNetworkClient(
            network,
            policy,
            NetworkLimits(maxRetries: 0),
          ),
          openVault: vault.open,
          createPlayer: (_) => player,
        );
        addTearDown(session.close);
        final db = session.database;
        final load = ImportCatalogue(
          XtreamCatalogue(db, session.network, session.vault, now: () => now),
        );
        final refresh = RefreshCatalogue(load, now: () => now);
        addTearDown(refresh.dispose);
        final events = <DatabaseChange>[];
        final sub = db.changes.listen(events.add);
        addTearDown(sub.cancel);
        Future<List<ImportProgress>> run() async {
          final result = refresh.progress
              .where((p) => p.complete || p.failure != null)
              .take(3)
              .toList();
          refresh.request(manual: true);
          refresh.request(manual: true);
          refresh.request();
          final rows = await result;
          await Future<void>.delayed(Duration.zero);
          return rows;
        }

        expect((await run()).every((p) => p.complete), isTrue);
        final movie = LibraryKey(LibraryKind.movies, '9');
        db.save(movie, enabled: true);
        db.setFavourite(ChannelId(9), enabled: true);
        await player.open(
          MediaKind.live,
          (_) async => MediaSource(
            Uri.parse('https://example.invalid/local'),
            StreamFormat.transportStream,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        events.clear();
        now = now.add(const Duration(days: 1));
        mode = 'broken';
        expect((await run()).map((p) => p.failure), [
          ImportFailure.unreachable,
          ImportFailure.unexpectedEmpty,
          ImportFailure.malformed,
        ]);
        expect(events, isEmpty);
        expect(LibraryKind.values.map(db.lastSuccess), everyElement(yesterday));
        expect(load.read(Shelf.live).items.first.title, 'News');
        expect(load.read(Shelf.movies).items.single.title, 'Film');
        expect(load.read(Shelf.series).items.single.title, 'Show');
        mode = 'remove';
        expect((await run()).every((p) => p.complete), isTrue);
        expect(load.read(Shelf.live).items.last.title, 'Headlines');
        expect(load.read(Shelf.movies).items.single.title, 'Other');
        expect(db.isSaved(movie), isTrue);
        expect(db.channels(ChannelPage(limit: 2)).last.favourite, isTrue);
        expect(events, List.filled(3, DatabaseChange.catalogue));
        mode = 'restore';
        expect((await run()).every((p) => p.complete), isTrue);
        expect(network.requests, 24);
        expect(player.commands, ['open']);
        final restored = sqlite ? openLocalDatabase(path) : db;
        if (sqlite) addTearDown(restored.close);
        expect(LibraryKind.values.map(restored.lastSuccess), everyElement(now));
        expect(
          restored.listings(LibraryPage(LibraryKind.movies)).single.title,
          'Film',
        );
        expect(restored.isSaved(movie), isTrue);
        expect(restored.isSaved(LibraryKey(LibraryKind.series, '9')), isFalse);
        expect(restored.channels(ChannelPage(limit: 2)).last.favourite, isTrue);
      },
    );
  }
}
