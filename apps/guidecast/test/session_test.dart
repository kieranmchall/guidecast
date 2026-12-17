import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:guidecast/guidecast.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

// A consumer knows only the contract and is unchanged across bindings.
class _Consumer {
  _Consumer(this.client);
  final NetworkClient client;
  Future<List<int>> read(Uri uri) async {
    final reply = await client.send(NetworkRequest(uri)).response;
    return reply.bytes.expand((bytes) => bytes).toList();
  }
}

void main() {
  late String path;
  setUp(() {
    final directory = Directory.systemTemp.createTempSync('guidecast_session_');
    addTearDown(() => directory.deleteSync(recursive: true));
    path = '${directory.path}/library.sqlite';
  });

  for (final fake in [true, false]) {
    test(
      'one session engine, replaceable binding and disposal with fake=$fake',
      () async {
        final account = VaultAccount.generate();
        final session = fake
            ? GuidecastSession(
                OriginPolicy(),
                account: account,
                databasePath: path,
                createPlayer: (_) => ScriptedPlayer(),
              )
            : GuidecastSession(
                OriginPolicy(),
                account: account,
                databasePath: path,
              );
        addTearDown(session.close);
        Future<int> open(PlayerEngine player) => player.open(
          MediaKind.live,
          (_) async => throw StateError('private failure'),
        );
        expect(session.player, same(session.player));
        await expectLater(open(session.player), throwsA(PlayerFailure.source));
        session.close();
        await expectLater(open(session.player), throwsA(PlayerFailure.closed));
      },
    );
  }

  for (final fake in [true, false]) {
    test('session supplies a single owned database with fake=$fake', () {
      final account = VaultAccount.generate();
      final session = fake
          ? GuidecastSession(
              OriginPolicy(),
              account: account,
              databasePath: path,
              openDatabase: (_) => MemoryDatabase(),
            )
          : GuidecastSession(
              OriginPolicy(),
              account: account,
              databasePath: path,
            );
      addTearDown(session.close);
      void refresh(LocalDatabase database) {
        database.beginCatalogue()
          ..stage(
            ChannelBatch([
              ChannelRecord(ChannelId(1), ChannelGroupId(1), 'Local'),
            ]),
          )
          ..commit();
      }

      refresh(session.database);
      expect(
        session.database.channels(ChannelPage(limit: 1)).single.channel.title,
        'Local',
      );
      expect(File(path).existsSync(), !fake);
      session.close();
      expect(session.database.beginCatalogue, throwsA(DatabaseFailure.closed));
    });
  }

  test('construction failure releases the database', () {
    final db = MemoryDatabase();
    expect(
      () => GuidecastSession(
        OriginPolicy(),
        account: VaultAccount.generate(),
        databasePath: path,
        openDatabase: (_) => db,
        openVault: (_) => throw VaultFailure.inaccessible,
      ),
      throwsA(VaultFailure.inaccessible),
    );
    expect(db.beginCatalogue, throwsA(DatabaseFailure.closed));
  });

  for (final fake in [true, if (Platform.isMacOS) false]) {
    test('vault consumer uses the active scope with fake=$fake', () async {
      final account = VaultAccount.generate();
      final store = FakeVaultStore();
      GuidecastSession create() => fake
          ? GuidecastSession(
              OriginPolicy(),
              account: account,
              databasePath: path,
              openVault: store.open,
            )
          : GuidecastSession(
              OriginPolicy(),
              account: account,
              databasePath: path,
            );
      Future<void> restore(CredentialVault vault) async {
        expect(
          (await vault.read(VaultKey.guide)).url == 'https://guide.invalid',
          isTrue,
        );
      }

      final session = create();
      addTearDown(() async {
        final cleanup = create();
        await cleanup.vault.clear();
        cleanup.close();
      });
      await session.vault.replace(GuideAddress('https://guide.invalid'));
      session.close();
      await expectLater(restore(session.vault), throwsA(VaultFailure.closed));
      final next = create();
      await restore(next.vault);
      next.close();
    });
  }

  for (final fake in [true, false]) {
    test('session owns one client and can substitute fake=$fake', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var requests = 0;
      server.listen((request) {
        requests++;
        request.response.add([1, 2]);
        request.response.close();
      });
      final uri = Uri.http('127.0.0.1:${server.port}', '/');
      final policy = OriginPolicy(consentedHttp: [uri]);
      final session = fake
          ? GuidecastSession(
              policy,
              account: VaultAccount.generate(),
              databasePath: path,
              connect: (origins) => ScopedNetworkClient(
                FakeNetworkTransport(
                  (_, _) => NetworkResponse(
                    200,
                    NetworkHeaders({}),
                    Stream.value([1, 2]),
                  ),
                ),
                origins,
                NetworkLimits(),
              ),
            )
          : GuidecastSession(
              policy,
              account: VaultAccount.generate(),
              databasePath: path,
            );
      final consumer = _Consumer(session.network);
      expect(await consumer.read(uri), [1, 2]);
      expect(requests, fake ? 0 : 1);
      session.close();
      await expectLater(consumer.read(uri), throwsA(NetworkFailure.closed));
    });
  }
}
