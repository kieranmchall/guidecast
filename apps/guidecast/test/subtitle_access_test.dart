import 'dart:async';

import 'package:account_application/subtitles.dart';
import 'package:account_data/subtitles.dart';
import 'package:account_domain/subtitles.dart';
import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_domain/subtitle_matching.dart';
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final class _Vault implements CredentialVault {
  _Vault(this.store);
  final CredentialVault store;
  final reads = <VaultKey<VaultSecret>>[];
  Completer<void>? gate;
  Object? failure;

  @override
  Future<T> read<T extends VaultSecret>(VaultKey<T> key) async {
    reads.add(key);
    if (failure case final error?) throw error;
    final result = await store.read(key);
    if (gate case final pending?) await pending.future;
    return result;
  }

  @override
  Future<void> replace(VaultSecret candidate) => store.replace(candidate);
  @override
  Future<void> delete(VaultKey<VaultSecret> key) => store.delete(key);
  @override
  Future<void> clear() => store.clear();
  @override
  void close() => store.close();
}

final class _Service implements SubtitleAuthenticator {
  _Service(this.grant);
  final OpenSubtitlesSession grant;
  int calls = 0, cancellations = 0;
  Object? failure;
  Completer<List<SubtitleFile>>? reply;

  @override
  Future<OpenSubtitlesSession> authenticate(SubtitleLogin login) async => grant;

  @override
  void cancel() {}

  Future<List<SubtitleFile>> search(
    OpenSubtitlesSession session,
    SubtitleMetadata query, {
    required Future<void> cancelled,
  }) async {
    calls++;
    cancelled.then((_) => cancellations++);
    if (failure case final error?) throw error;
    if (reply case final pending?) return pending.future;
    return [SubtitleFile(query)];
  }
}

void main() {
  final expiry = DateTime.utc(2031);
  final grant = OpenSubtitlesSession('synthetic-grant', expiry);
  const movie = OnDemandTarget('1', 'Orbit', format: 'mp4');
  const metadata = SubtitleMetadata(
    SubtitleMedia.movie,
    'Orbit',
    language: 'en',
  );
  late DateTime now;
  late FakeVaultStore store;
  late _Vault vault;
  late ScriptedPlayer player;
  late _Service service;
  late ManageSubtitleAccount settings;
  late WatchOnDemand watch;
  late SubtitleLookup lookup;
  late List<OnDemandProgress> events;
  late bool allowed;

  Future<void> flush() => Future<void>.delayed(Duration.zero);
  Future<List<SubtitleOffer>?> search() =>
      lookup.search(title: 'Orbit', language: 'en');
  Future<DateTime?> change({bool remove = false}) => settings.change(
    login: remove ? null : const SubtitleLogin('synthetic', 'input'),
    authorize: () async => null,
    current: () => true,
    committing: () {},
  );

  setUp(() async {
    now = DateTime.utc(2030);
    allowed = true;
    final db = MemoryDatabase();
    addTearDown(db.close);
    db.beginSection(LibraryKind.movies)
      ..stage([ListingRow('1', 'Orbit', format: 'mp4')])
      ..commit();
    store = FakeVaultStore();
    vault = _Vault(store.open(VaultAccount.generate()));
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://fixture.invalid', 'synthetic', 'input'),
    );
    await vault.replace(grant);
    player = ScriptedPlayer();
    addTearDown(player.dispose);
    final session = XtreamOnDemandSession(player, db, vault, OriginPolicy());
    service = _Service(grant);
    final directory = SessionSubtitleDirectory(
      session,
      () => now,
      service.search,
    );
    addTearDown(directory.close);
    settings = ManageSubtitleAccount(
      StoredSubtitleAccount(vault, () => now, authenticator: service),
      () => now,
      onCommit: directory.accountChanging,
    );
    addTearDown(settings.close);
    watch = WatchOnDemand(session, subtitles: directory);
    addTearDown(watch.stop);
    events = [];
    final sub = watch.start(movie, () => allowed).listen(events.add);
    addTearDown(sub.cancel);
    await flush();
    lookup = watch.openSubtitleSearch(events.last.information!)!;
    vault.reads.clear();
  });

  test('invalid titles never dispatch or read a grant', () async {
    for (final title in [
      'https://fixture.invalid/secret',
      'stream/opaque',
      'file:private',
    ]) {
      await expectLater(
        lookup.search(title: title, language: 'en'),
        throwsA(SubtitleSearchProblem.title),
      );
    }
    expect(vault.reads, isEmpty);
    expect(service.calls, 0);
  });

  test(
    'only the subtitle session is read, before dispatch and on reply',
    () async {
      expect(await search(), hasLength(1));
      expect(vault.reads, [VaultKey.openSubtitles, VaultKey.openSubtitles]);
      expect(player.commands, ['open']);
    },
  );

  test(
    'secure storage failures are distinct, redacted and fail closed',
    () async {
      for (final entry in <Object, SubtitleSearchProblem>{
        VaultFailure.missing: SubtitleSearchProblem.notConnected,
        VaultFailure.inaccessible: SubtitleSearchProblem.sessionInaccessible,
        VaultFailure.denied: SubtitleSearchProblem.sessionDenied,
        VaultFailure.failed: SubtitleSearchProblem.sessionStorage,
        VaultFailure.invalid: SubtitleSearchProblem.sessionInvalid,
        VaultFailure.cleanupRequired: SubtitleSearchProblem.sessionCleanup,
        VaultFailure.closed: SubtitleSearchProblem.sessionClosed,
        StateError('synthetic-grant'): SubtitleSearchProblem.sessionUnknown,
      }.entries) {
        vault.failure = entry.key;
        await expectLater(search(), throwsA(entry.value));
      }
      expect(service.calls, 0);
      expect(player.commands, ['open']);
    },
  );

  test('only safe search failures cross the integration boundary', () async {
    for (final entry in <Object, SubtitleSearchProblem>{
      for (final error in [
        SubtitleSearchProblem.empty,
        SubtitleSearchProblem.quota,
        SubtitleSearchProblem.offline,
        SubtitleSearchProblem.expired,
        SubtitleSearchProblem.malformed,
        SubtitleSearchProblem.timeout,
      ])
        error: error,
      TimeoutException('synthetic-grant'): SubtitleSearchProblem.timeout,
      StateError('synthetic-grant'): SubtitleSearchProblem.unknown,
      SubtitleSearchProblem.fileSize: SubtitleSearchProblem.unknown,
    }.entries) {
      service.failure = entry.key;
      await expectLater(search(), throwsA(entry.value));
    }
    expect(player.commands, ['open']);
  });

  for (final action in ['stop', 'edit', 'relock', 'expiry', 'disconnect']) {
    test('$action during a vault read prevents dispatch', () async {
      final gate = vault.gate = Completer<void>();
      final result = expectLater(search(), switch (action) {
        'expiry' => throwsA(SubtitleSearchProblem.expired),
        'disconnect' => throwsA(SubtitleSearchProblem.sessionChanged),
        'relock' => throwsA(SubtitleSearchProblem.denied),
        _ => completion(isNull),
      });
      await flush();
      expect(vault.reads, [VaultKey.openSubtitles]);
      switch (action) {
        case 'stop':
          watch.stop();
        case 'edit':
          lookup.cancel();
        case 'relock':
          allowed = false;
        case 'expiry':
          now = expiry;
        case 'disconnect':
          await change(remove: true);
      }
      gate.complete();
      await result;
      await flush();
      expect(service.calls, 0);
      if (action == 'relock') expect(events.last.phase, OnDemandPhase.denied);
      expect(player.commands, [
        'open',
        if (action == 'stop' || action == 'relock') 'stop',
      ]);
    });
  }

  test(
    'an edit retires the old adapter even if it replies after retry',
    () async {
      final reply = service.reply = Completer<List<SubtitleFile>>();
      final first = search();
      await flush();
      service.reply = null;
      final offers = await search();
      expect(offers, hasLength(1));
      expect(await first, isNull);
      expect(service.cancellations, 1);
      reply.completeError(StateError('synthetic-grant'));
      await flush();
      expect(
        () => lookup.choose(offers!.single),
        throwsA(SubtitleSearchProblem.noReceiver),
      );
      expect(player.commands, ['open']);
    },
  );

  test('a failed Settings write releases the guard and preserves the saved session', () async {
    store.failure = VaultFailure.denied;
    await expectLater(
      change(),
      throwsA(
        isA<SubtitleFailure>().having((e) => e.code, 'diagnostic', 'OS422'),
      ),
    );
    store.failure = null;
    expect(await search(), hasLength(1));
    expect(await vault.read(VaultKey.openSubtitles), same(grant));
    expect(player.commands, ['open']);
  });

  for (final remove in [true, false]) {
    test(
      'pending Settings mutation retires a search even for an identical grant, remove=$remove',
      () async {
        final ack = Completer<void>();
        final notificationCount = Completer<int>();
        store.afterMutation = () {
          // Observe ordering here, but assert outside the vault error mapper.
          notificationCount.complete(service.cancellations);
          return ack.future;
        };
        final reply = service.reply = Completer<List<SubtitleFile>>();
        final result = expectLater(
          search(),
          throwsA(SubtitleSearchProblem.sessionChanged),
        );
        await flush();
        expect(service.calls, 1);
        final write = change(remove: remove);
        final beforeAcknowledgement = await notificationCount.future;
        await result;
        expect(beforeAcknowledgement, 1);
        expect(service.cancellations, 1);
        await expectLater(
          search(),
          throwsA(SubtitleSearchProblem.sessionChanged),
        );
        expect(service.calls, 1);
        ack.complete();
        await write;
        reply.completeError(StateError('synthetic-grant'));
        service.reply = null;
        if (remove) {
          await expectLater(
            search(),
            throwsA(SubtitleSearchProblem.notConnected),
          );
        } else {
          expect(await search(), hasLength(1));
        }
        expect(service.cancellations, 1);
        expect(player.commands, ['open']);
      },
    );
  }

  test('a reply cannot outlive expiry, credential rotation or secure storage access', () async {
    for (final action in ['expiry', 'token', 'lifetime', 'delete', 'denied']) {
      now = DateTime.utc(2030);
      vault.failure = null;
      await vault.replace(grant);
      final reply = service.reply = Completer<List<SubtitleFile>>();
      final result = search();
      await flush();
      switch (action) {
        case 'expiry':
          now = expiry;
        case 'token':
          await vault.replace(OpenSubtitlesSession('replacement', expiry));
        case 'lifetime':
          await vault.replace(
            OpenSubtitlesSession(grant.token, DateTime.utc(2032)),
          );
        case 'delete':
          await vault.delete(VaultKey.openSubtitles);
        case 'denied':
          vault.failure = VaultFailure.denied;
      }
      reply.complete([SubtitleFile(metadata)]);
      await expectLater(
        result,
        throwsA(switch (action) {
          'expiry' => SubtitleSearchProblem.expired,
          'delete' => SubtitleSearchProblem.notConnected,
          'denied' => SubtitleSearchProblem.sessionDenied,
          _ => SubtitleSearchProblem.sessionChanged,
        }),
      );
      expect(player.commands, ['open']);
    }
  });
}
