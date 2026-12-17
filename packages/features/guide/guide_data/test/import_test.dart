import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:guide_data/guide_data.dart';
import 'package:guide_domain/guide_domain.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

const row =
    '<programme channel="a" start="20261025013000 +0100" stop="20261025013000 +0000"><title>Été &amp; Fall</title></programme>';
const feed =
    '<?xml version="1.0"?><!DOCTYPE tv SYSTEM "xmltv.dtd"><tv><channel id="a"/>$row</tv>';

void main() {
  final start = DateTime.utc(2026, 10, 25, 0, 30);
  final end = start.add(const Duration(hours: 1));
  late MemoryDatabase db;
  late CredentialVault vault;
  setUp(() async {
    db = MemoryDatabase();
    addTearDown(db.close);
    db.beginSection(LibraryKind.live)
      ..stage([
        ListingRow('1', 'News', guideId: 'a'),
        ListingRow('2', 'Not found', guideId: 'A'),
      ])
      ..commit();
    vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials(
        'https://example.invalid/base',
        'synthetic-user',
        'synthetic-password',
      ),
    );
  });
  ProviderGuide setup(Stream<List<int>> bytes, {int status = 200}) {
    final network = ScopedNetworkClient(
      FakeNetworkTransport((request, _) {
        expect(request.uri.path, '/base/xmltv.php');
        expect(
          request.uri.queryParameters.keys,
          unorderedEquals(['username', 'password']),
        );
        return NetworkResponse(status, NetworkHeaders({}), bytes);
      }),
      OriginPolicy(),
      NetworkLimits(maxRetries: 0),
    );
    addTearDown(network.close);
    return ProviderGuide(db, network, vault, now: () => start);
  }

  for (final compressed in [false, true]) {
    test(
      'split bytes, exact IDs and repeated autumn hour, gzip=$compressed',
      () async {
        final raw = utf8.encode(feed);
        final bytes = compressed ? gzip.encode(raw) : raw;
        final guide = setup(Stream.fromIterable(bytes.map((b) => [b])));
        await guide.refresh();
        expect(guide.lastSuccess, start);
        final programme = guide.read('1', start, end).single;
        expect(
          [programme.start, programme.stop, programme.title],
          [start, end, 'Été & Fall'],
        );
        expect(guide.read('2', start, end), isEmpty);
        expect(
          guide.read('1', end, end.add(const Duration(hours: 1))),
          isEmpty,
        );
      },
    );
  }
  test(
    'truncated batch, malformed dates, empty and ambiguous replacements',
    () async {
      ProviderGuide xml(String text) => setup(Stream.value(utf8.encode(text)));
      await xml(feed).refresh();
      for (final broken in [
        '',
        'x',
        '<tv/>',
        '<error/>',
        feed.replaceFirst('20261025', '20260230'),
        feed.replaceFirst('</tv>', row * 300),
        feed.replaceFirst('</title>', '</other>'),
      ]) {
        final next = xml(broken);
        await expectLater(next.refresh(), throwsA(GuideFailure.invalid));
        expect(next.read('1', start, end).single.title, 'Été & Fall');
        expect(next.lastSuccess, start);
      }
      final duplicate = xml(feed.replaceFirst(row, '<channel id="a"/>$row'));
      await duplicate.refresh();
      expect(duplicate.read('1', start, end), isEmpty);
    },
  );
  test('refusal and transport failure keep last good records', () async {
    await setup(Stream.value(utf8.encode(feed))).refresh();
    final blocked = setup(const Stream.empty(), status: 403);
    await expectLater(blocked.refresh(), throwsA(GuideFailure.denied));
    final offline = setup(Stream.error(NetworkFailure.offline));
    await expectLater(offline.refresh(), throwsA(GuideFailure.unavailable));
    expect(offline.read('1', start, end), hasLength(1));
  });
  test('cancellation can never publish a partial batch', () async {
    final controller = StreamController<List<int>>();
    final guide = setup(controller.stream);
    final work = guide.refresh();
    await Future<void>.delayed(Duration.zero);
    controller.add(utf8.encode(feed.replaceFirst('</tv>', row * 300)));
    await Future<void>.delayed(Duration.zero);
    guide.cancel();
    controller.close();
    await expectLater(work, throwsA(GuideFailure.cancelled));
    expect(guide.lastSuccess, isNull);
  });
}
