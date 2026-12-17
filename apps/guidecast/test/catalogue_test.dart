import 'dart:convert';
import 'dart:io';

import 'package:catalogue_application/catalogue_application.dart';
import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  for (final sqlite in [false, true]) {
    test(
      'mixed provider, scoped retry and offline restore with sqlite=$sqlite',
      () async {
        final dir = Directory.systemTemp.createTempSync('guidecast_import_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final path = '${dir.path}/library.sqlite';
        LocalDatabase open() =>
            sqlite ? openLocalDatabase(path) : MemoryDatabase();
        final vault = FakeVaultStore().open(VaultAccount.generate());
        addTearDown(vault.close);
        await vault.replace(
          ProviderCredentials(
            'https://provider.invalid/base',
            'synthetic-user',
            'synthetic-password',
          ),
        );
        final actions = <String>[];
        var failed = true;
        var offline = false;
        var valid = true;
        final transport = FakeNetworkTransport((request, attempt) {
          final params = request.uri.queryParameters;
          valid =
              valid &&
              request.uri.path == '/base/player_api.php' &&
              params['username'] == 'synthetic-user' &&
              params['password'] == 'synthetic-password';
          final action = params['action']!;
          actions.add(action);
          if (offline) throw NetworkFailure.offline;
          final payload = switch (action) {
            'get_live_categories' ||
            'get_vod_categories' ||
            'get_series_categories' => '[{"category_id":"9","category_name":"Music"},{"category_id":3,"category_name":"Travel"}]',
            'get_live_streams' => '[{"stream_id":"42","name":"Coast","category_id":"9","category_ids":[3,9],"stream_icon":"https://cdn.invalid/art/coast.png","epg_channel_id":"coast.tv"},{"stream_id":1,"name":"Coast"}]',
            'get_vod_streams' =>
              failed ? '[{"stream_id":1,"name":"Never published"},' : '[{"stream_id":42,"name":"Coast","container_extension":"mp4","added":"15","plot":"Ocean","rating":7.5,"year":2026,"direct_source":"https://media.invalid/synthetic-password","stream_icon":"https://cdn.invalid/i.png?token=sentinel"}]',
            'get_series' => '[{"series_id":42,"name":"Coast","cover":"/coast.jpg"},{"series_id":"show-8","name":"München 🎞"}]',
            _ => throw StateError('Unexpected API action'),
          };
          final bytes = utf8.encode(payload);
          return NetworkResponse(
            200,
            NetworkHeaders({}),
            Stream.fromIterable(bytes.map((v) => [v])),
          );
        });
        final client = ScopedNetworkClient(
          transport,
          OriginPolicy(),
          NetworkLimits(maxRetries: 0),
        );
        addTearDown(client.close);
        var db = open();
        addTearDown(db.close);
        ImportCatalogue attach() =>
            ImportCatalogue(XtreamCatalogue(db, client, vault));
        final useCase = attach();
        final events = <DatabaseChange>[];
        final sub = useCase.changes.listen((_) {
          events.add(DatabaseChange.catalogue);
        });
        addTearDown(sub.cancel);
        final first = await useCase().toList();
        expect(valid, isTrue);
        expect(first.where((p) => p.complete).map((p) => p.shelf), [
          Shelf.live,
          Shelf.series,
        ]);
        expect(
          first.singleWhere((p) => p.failure != null).failure,
          ImportFailure.malformed,
        );
        expect(events, hasLength(2));
        expect(useCase.read(Shelf.movies).total, isNull);
        expect(db.groups(LibraryPage(LibraryKind.movies)), isEmpty);
        expect(useCase.read(Shelf.live).items.map((v) => v.id.providerId), [
          '42',
          '1',
        ]);
        expect(useCase.read(Shelf.series).items.last.id.providerId, 'show-8');
        expect(useCase.read(Shelf.series).items.last.title, 'München 🎞');
        expect(actions, [
          'get_live_categories',
          'get_live_streams',
          'get_vod_categories',
          'get_vod_streams',
          'get_series_categories',
          'get_series',
        ]);
        failed = false;
        final retry = await useCase(retry: Shelf.movies).toList();
        expect(retry.last.complete, isTrue);
        expect(actions.skip(6), ['get_vod_categories', 'get_vod_streams']);
        expect(events, hasLength(3));
        useCase.cancel();
        await sub.cancel();
        offline = true;
        if (sqlite) {
          db.close();
          final bytes = latin1.decode(File(path).readAsBytesSync());
          for (final marker in [
            'synthetic-user',
            'synthetic-password',
            'sentinel',
            'media.invalid',
            'Never published',
          ]) {
            expect(bytes.contains(marker), isFalse);
          }
          db = open();
          addTearDown(db.close);
        }
        final restored = attach();
        expect(await restored().toList(), isEmpty);
        expect(actions, hasLength(8));
        final pages = Shelf.values.map((s) => restored.read(s));
        expect(pages.map((p) => p.total), [2, 1, 2]);
        expect(pages.map((p) => p.items.first.id).toSet(), hasLength(3));
        expect(
          pages.expand((p) => p.items).where((v) => v.title == 'Coast'),
          hasLength(4),
        );
        for (final kind in LibraryKind.values) {
          expect(db.groups(LibraryPage(kind)).map((v) => v.title), [
            'Music',
            'Travel',
          ]);
          expect(db.listings(LibraryPage(kind)).first.id, '42');
        }
        final live = db.listings(LibraryPage(LibraryKind.live));
        expect(live.first.groups, ['9', '3']);
        expect(live.first.artwork, 'https://cdn.invalid/art/coast.png');
        expect(live.first.guideId, 'coast.tv');
        expect(live.last.artwork, isNull);
        final movie = db.listings(LibraryPage(LibraryKind.movies)).single;
        expect(
          [
            movie.format,
            movie.added,
            movie.summary,
            movie.rating,
            movie.year,
            movie.artwork,
          ],
          ['mp4', '15', 'Ocean', '7.5', '2026', null],
        );
        expect(
          db.listings(LibraryPage(LibraryKind.series)).first.artwork,
          '/coast.jpg',
        );
      },
    );
  }
}
