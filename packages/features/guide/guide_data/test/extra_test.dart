import 'dart:async';
import 'dart:convert';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:guide_data/guide_data.dart';
import 'package:guide_domain/guide_domain.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  final now = DateTime.utc(2026);
  final end = now.add(const Duration(hours: 1));
  const url =
      'https://guide.invalid/synthetic-key/list.xml?token=test-value&private-marker';
  const replacement = 'https://guide.invalid/new.xml';
  String feed(String title) =>
      '<tv><channel id="a"/><channel id="b"/>'
      '<programme channel="a" start="20260101000000 Z" stop="20260101010000 Z"><title>Extra overlap</title></programme>'
      '<programme channel="b" start="20260101000000 Z" stop="20260101010000 Z"><title>$title</title></programme></tv>';
  late MemoryDatabase db;
  late CredentialVault vault;
  late FakeVaultStore store;
  late FakeNetworkTransport network;
  late ExtraGuide extra;
  late ProviderGuide repository;
  late String body;
  late int code;
  void Function()? onSend;
  setUp(() async {
    code = 200;
    body = feed('Extra station');
    onSend = null;
    db = MemoryDatabase();
    addTearDown(db.close);
    db.beginSection(LibraryKind.live)
      ..stage([
        ListingRow('1', 'First', guideId: 'a'),
        ListingRow('2', 'Second', guideId: 'b'),
      ])
      ..commit(success: now);
    db.beginGuide(GuideSource.provider)
      ..stage([
        GuideStation('a'),
        GuideInterval(
          'a',
          now,
          now.add(const Duration(minutes: 15)),
          'Original',
        ),
      ])
      ..commit(now);
    store = FakeVaultStore();
    vault = store.open(VaultAccount.generate());
    addTearDown(vault.close);
    network = FakeNetworkTransport((request, _) {
      expect(request.headers, isEmpty);
      expect(request.uri.host, 'guide.invalid');
      onSend?.call();
      return NetworkResponse(
        code,
        NetworkHeaders({}),
        Stream.value(utf8.encode(body)),
      );
    });
    final client = ScopedNetworkClient(
      network,
      OriginPolicy(),
      NetworkLimits(maxRetries: 0),
    );
    addTearDown(client.close);
    repository = ProviderGuide(db, client, vault);
    extra = ExtraGuide(db, client, vault, now: () => now);
    addTearDown(extra.cancel);
  });
  test(
    'station precedence, provider gaps, manual refresh, update and removal',
    () async {
      await extra.replace(url);
      expect(repository.read('1', now, end).single.title, 'Original');
      expect(
        repository.read('1', now.add(const Duration(minutes: 20)), end),
        isEmpty,
      );
      expect(repository.read('2', now, end).single.title, 'Extra station');
      body = feed('Updated');
      await extra.refresh();
      expect(repository.read('2', now, end).single.title, 'Updated');
      body = feed('Replacement');
      await extra.replace(replacement);
      expect((await vault.read(VaultKey.guide)).url == replacement, isTrue);
      expect(repository.read('2', now, end).single.title, 'Replacement');
      await extra.remove();
      expect(extra.saved, isNull);
      await expectLater(
        vault.read(VaultKey.guide),
        throwsA(VaultFailure.missing),
      );
      expect(repository.read('2', now, end), isEmpty);
      expect(repository.read('1', now, end).single.title, 'Original');
      expect(db.lastSuccess(LibraryKind.live), now);
      expect(network.requests, 3);
    },
  );
  test('interrupted, empty, denied or unwritable replacement preserves both sources and vault', () async {
    await extra.replace(url);
    for (final invalid in [
      '<tv>',
      '<tv/>',
      '<tv><channel id="a"/></tv>',
      feed('Orphan')
          .replaceAll('channel="a"', 'channel="unknown"')
          .replaceAll('channel="b"', 'channel="unknown"'),
      feed('Duplicate')
          .replaceFirst('</tv>', '<channel id="a"/><channel id="b"/></tv>'),
    ]) {
      body = invalid;
      await expectLater(
        extra.replace(replacement),
        throwsA(GuideFailure.invalid),
      );
      expect(extra.saved, now);
      expect((await vault.read(VaultKey.guide)).url == url, isTrue);
      expect(repository.read('2', now, end).single.title, 'Extra station');
    }
    body = feed('Changed');
    code = 403;
    await expectLater(extra.refresh(), throwsA(GuideFailure.denied));
    code = 200;
    onSend = () => store.failure = VaultFailure.denied;
    await expectLater(
      extra.replace(replacement),
      throwsA(GuideFailure.storage),
    );
    store.failure = null;
    expect((await vault.read(VaultKey.guide)).url == url, isTrue);
    expect(repository.read('1', now, end).single.title, 'Original');
    expect(repository.read('2', now, end).single.title, 'Extra station');
    final load = db.beginGuide(GuideSource.provider);
    await expectLater(extra.remove(), throwsA(GuideFailure.storage));
    load.rollback();
    expect((await vault.read(VaultKey.guide)).url == url, isTrue);
    expect(extra.saved, now);
  });
  test('reject unsafe origins before dispatch and redact encoded path and query echoes', () async {
    for (final address in [
      'http://guide.invalid',
      'file:///tmp/a',
      'https://user@guide.invalid/',
      'https://guide.invalid/#key',
    ]) {
      await expectLater(extra.replace(address), throwsA(GuideFailure.invalid));
    }
    expect(network.requests, 0);
    for (final value in [
      'synthetic-key',
      'test%2Dvalue',
      'guide.invalid',
      'private-marker',
      'private%2Dmarker',
    ]) {
      body = feed(value);
      await extra.replace(url);
      expect(repository.read('2', now, end).single.title, 'Programme');
    }
  });
  for (final operation in ['add', 'replace', 'remove']) {
    test(
      'cancellation during a dispatched vault $operation restores the previous pair',
      () async {
        if (operation != 'add') await extra.replace(url);
        final started = Completer<void>();
        final release = Completer<void>();
        store.afterMutation = () {
          store.afterMutation = null;
          started.complete();
          return release.future;
        };
        body = feed('Pending');
        final result = expectLater(
          operation == 'remove' ? extra.remove() : extra.replace(replacement),
          throwsA(GuideFailure.cancelled),
        );
        await started.future;
        extra.cancel();
        release.complete();
        await result;
        if (operation == 'add') {
          await expectLater(
            vault.read(VaultKey.guide),
            throwsA(VaultFailure.missing),
          );
          expect(extra.saved, isNull);
        } else {
          expect((await vault.read(VaultKey.guide)).url == url, isTrue);
          expect(repository.read('2', now, end).single.title, 'Extra station');
          expect(extra.saved, now);
        }
        expect(repository.read('1', now, end).single.title, 'Original');
        db.beginGuide(GuideSource.extra).rollback();
      },
    );
  }
  test('serialize changes and cancel without publishing', () async {
    final first = extra.replace(url);
    await expectLater(extra.remove(), throwsA(GuideFailure.unavailable));
    extra.cancel();
    await expectLater(first, throwsA(GuideFailure.cancelled));
    expect(extra.saved, isNull);
  });
}
