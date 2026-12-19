import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:account_application/account_application.dart';
import 'package:account_application/subtitles.dart';
import 'package:account_data/account_data.dart';
import 'package:account_data/subtitles.dart';
import 'package:account_domain/subtitles.dart';
import 'package:account_presentation/account_presentation.dart';
import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show AppLifecycleState, Size, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/subtitle_matching.dart';
import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';
import 'package:protection_application/protection_application.dart';
import 'package:protection_data/protection_data.dart';
import 'package:protection_domain/protection_domain.dart' show PinFailure;
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final class _ArchiveFailure implements LocalDatabase {
  Object? error;
  void Function()? onRevoke;
  @override
  late final subtitleChoices = SubtitleChoices(
    read: (_) => null,
    save: (_, _) => false,
    archiveSample: () => null,
    revokeArchive: () {
      if (error case final failure?) throw failure;
      onRevoke?.call();
    },
  );
  @override
  void close() {}
  @override
  void relockGroups([LibraryKey? only]) => throw DatabaseFailure.storage;
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('Unexpected database call');
}

final class _CleanupFailure implements SubtitleArchive {
  int attempts = 0;

  @override
  void clear() {
    attempts++;
    throw StateError('private-marker');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('Unexpected archive access');
}

final class _Service implements SubtitleAuthenticator {
  _Service(this.grant);
  final OpenSubtitlesSession grant;
  final queries = <SubtitleMetadata>[];
  Completer<List<SubtitleFile>>? pending;

  int cancellations = 0, aborted = 0;
  late SubtitleFile match;
  final chosen = <SubtitleFile>[];
  late StreamController<List<int>> chunks;

  Stream<List<int>> deliver(
    OpenSubtitlesSession session,
    SubtitleFile file, {
    required Future<void> cancelled,
  }) {
    if (session.token != grant.token || session.expiresAt != grant.expiresAt) {
      throw StateError('wrong grant');
    }
    chosen.add(file);
    cancelled.then((_) => aborted++);
    chunks = StreamController<List<int>>();
    return chunks.stream;
  }

  @override
  Future<OpenSubtitlesSession> authenticate(SubtitleLogin login) async {
    if (login.username != 'synthetic-viewer' ||
        login.password != 'synthetic-input') {
      throw SubtitleCause.rejected;
    }
    return grant;
  }

  @override
  void cancel() {}

  Future<List<SubtitleFile>> search(
    OpenSubtitlesSession session,
    SubtitleMetadata query, {
    required Future<void> cancelled,
  }) async {
    queries.add(query);
    if (session.token != grant.token) throw StateError('wrong grant');
    if (pending case final reply?) {
      cancelled.then((_) => cancellations++);
      return reply.future;
    }
    return [
      if (query.media == SubtitleMedia.movie)
        SubtitleFile(
          SubtitleMetadata(
            query.media,
            query.title,
            language: query.language,
            year: 1982,
            release: 'Earlier version',
          ),
        ),
      match = SubtitleFile(
        SubtitleMetadata(
          query.media,
          query.title,
          year: query.year,
          number: query.number,
          episodeTitle: query.episodeTitle,
          language: query.language,
          release: 'Festival cut',
          framesPerSecond: 24,
          hearingImpaired: true,
        ),
      ),
    ];
  }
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

  GuidecastSession localSession(
    LocalDatabase db,
    _Prepared source,
    FakeVaultStore store, {
    SubtitleArchive? archive,
    _Service? service,
    SubtitleDeliveryAdapter? delivery,
    bool reuse = false,
    VaultAccount? account,
  }) => GuidecastSession(
    OriginPolicy(),
    account: account ?? VaultAccount.generate(),
    databasePath: 'unused',
    openDatabase: (_) => db,
    openVault: store.open,
    preparedSubtitles: source,
    subtitleAuthenticator: service,
    subtitleSearch: service?.search,
    subtitleDelivery: delivery,
    reuseSubtitleDownloads: reuse,
    subtitleArchive: archive,
    createPlayer: (_) => ScriptedPlayer(),
    connect: (policy) => ScopedNetworkClient(
      FakeNetworkTransport((_, _) => throw NetworkFailure.offline),
      policy,
      NetworkLimits(maxRetries: 0),
    ),
  );

  GuidecastSession Function() libraryOpener(
    Directory temp, {
    SubtitleArchive? archive,
    _Service? service,
  }) {
    final store = FakeVaultStore(), account = VaultAccount.generate();
    return () => GuidecastSession(
      OriginPolicy(),
      account: account,
      databasePath: '${temp.path}/library.sqlite',
      subtitleArchive: archive,
      subtitleAuthenticator: service,
      subtitleSearch: service?.search,
      subtitleDelivery: service?.deliver,
      reuseSubtitleDownloads: service != null,
      openVault: store.open,
      createPlayer: (_) => ScriptedPlayer(),
      connect: (policy) => ScopedNetworkClient(
        FakeNetworkTransport((_, _) => throw NetworkFailure.offline),
        policy,
        NetworkLimits(),
      ),
    );
  }

  test(
    'relock without a directory revokes prior archive access across launches',
    () {
      final temp = Directory.systemTemp.createTempSync('subtitle-relock-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final open = libraryOpener(temp);
      final first = open();
      _seed(first.database, DateTime.utc(2030));
      final key = (item: ProgressKey.movie('1'), fingerprint: 'a' * 64);
      final link = (nonce: 'b' * 64, proof: 'c' * 64);
      first.database.subtitleChoices.save(
        key,
        SubtitleChoice.file(_digest, binding: link),
      );
      first.close();
      final second = open();
      expect(second.database.subtitleChoices.read(key)?.binding, link);
      second.revokeSubtitleAccess();
      second.close();
      final third = open();
      expect(third.database.subtitleChoices.read(key)?.binding, isNull);
      third.close();
    },
  );

  for (final cleanup in [false, true]) {
    test('relock with no service retries at shutdown, cleanup=$cleanup', () {
      final temp = Directory.systemTemp.createTempSync('subtitle-relock-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final open = libraryOpener(temp);
      final first = open();
      _seed(first.database, DateTime.utc(2030));
      final key = (item: ProgressKey.movie('1'), fingerprint: 'a' * 64);
      final link = (nonce: 'b' * 64, proof: 'c' * 64);
      first.database.subtitleChoices.save(
        key,
        SubtitleChoice.file(_digest, binding: link),
      );
      first.close();
      final second = open();
      final db = _ArchiveFailure()
        ..onRevoke = second.database.subtitleChoices.revokeArchive
        ..error = DatabaseFailure.busy;
      final archive = _CleanupFailure();
      final session = localSession(
        db,
        _Prepared(),
        FakeVaultStore(),
        archive: cleanup ? archive : null,
      );
      expect(session.revokeSubtitleAccess, throwsA(DatabaseFailure.busy));
      expect(second.database.subtitleChoices.read(key)?.binding, link);
      db.error = null;
      session.close();
      second.close();
      final third = open();
      addTearDown(third.close);
      expect(third.database.subtitleChoices.read(key)?.binding, isNull);
      expect(archive.attempts, cleanup ? 2 : 0);
    });
  }

  for (final active in [false, true]) {
    test(
      'restart retires a failed revocation and cleanup, directory=$active',
      () {
        final temp = Directory.systemTemp.createTempSync('subtitle-recovery-');
        addTearDown(() => temp.deleteSync(recursive: true));
        final archive = _CleanupFailure();
        final service = _Service(
          OpenSubtitlesSession('synthetic', DateTime.utc(2031)),
        );
        final open = libraryOpener(
          temp,
          archive: archive,
          service: active ? service : null,
        );
        final first = open();
        _seed(first.database, DateTime.utc(2030));
        final key = (item: ProgressKey.movie('1'), fingerprint: 'a' * 64);
        final link = (nonce: 'b' * 64, proof: 'c' * 64);
        expect(
          first.database.subtitleChoices.save(
            key,
            SubtitleChoice.file(_digest, binding: link),
          ),
          isTrue,
        );
        first.close();
        final broken = open();
        expect(broken.database.subtitleChoices.read(key)?.binding, link);
        if (active) {
          final onDemand = XtreamOnDemandSession(
            broken.player,
            broken.database,
            broken.vault,
            broken.origins,
          );
          expect(
            broken.openSubtitleDirectory(onDemand, () => DateTime.utc(2030)),
            isNotNull,
          );
        }
        // No writes are possible on this handle, including at shutdown.
        broken.database.close();
        expect(broken.revokeSubtitleAccess, throwsA(DatabaseFailure.closed));
        broken.close();
        // A closed handle cannot prove ownership even for cleanup.
        expect(archive.attempts, 0);
        final attempts = archive.attempts;
        final recovered = open();
        expect(archive.attempts, attempts + 1);
        expect(recovered.database.subtitleChoices.archiveSample(), isNull);
        expect(recovered.database.subtitleChoices.read(key)?.binding, isNull);
        expect(recovered.database.subtitleChoices.read(key)?.digest, _digest);
        recovered.close();
        // The cleanup callback failed even though the database recovered.
        // An intervening host without an archive cannot acknowledge it.
        libraryOpener(temp)().close();
        final retry = open();
        addTearDown(retry.close);
        expect(archive.attempts, attempts + 2);
        expect(service.queries, isEmpty);
      },
    );
  }

  test('a late relock and close cannot erase a new host archive', () {
    final temp = Directory.systemTemp.createTempSync('subtitle-overlap-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final archive = OrderedSubtitleArchive();
    final open = libraryOpener(temp, archive: archive);
    final old = open();
    _seed(old.database, DateTime.utc(2030));
    final current = open();
    final key = (item: ProgressKey.movie('1'), fingerprint: 'a' * 64);
    final link = (nonce: 'b' * 64, proof: 'c' * 64);
    expect(
      current.database.subtitleChoices.save(
        key,
        SubtitleChoice.file(_digest, binding: link),
      ),
      isTrue,
    );
    archive.write(link.nonce, _caption.codeUnits);
    expect(old.revokeSubtitleAccess, throwsA(DatabaseFailure.busy));
    old.close();
    expect(archive.read(link.nonce), _caption.codeUnits);
    expect(current.database.subtitleChoices.read(key)?.binding, link);
    current.close();
    final next = open();
    addTearDown(next.close);
    expect(next.database.subtitleChoices.read(key)?.binding, link);
  });

  test('archive evicts the same slot as SQLite after reopening', () {
    final temp = Directory.systemTemp.createTempSync('archive-order-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final open = libraryOpener(temp);
    final folder = Directory('${temp.path}/private');
    var session = open();
    addTearDown(() => session.close());
    _seed(session.database, DateTime.utc(2030));
    var archive = _FixtureArchive(folder);
    SubtitleKey key(String video) =>
        (item: ProgressKey.movie('1'), fingerprint: video * 64);
    void choose(String video, String slot) {
      final choices = session.database.subtitleChoices;
      final old = choices.read(key(video))?.binding;
      final link = (nonce: slot * 64, proof: 'f' * 64);
      expect(
        choices.save(key(video), SubtitleChoice.file(_digest, binding: link)),
        isTrue,
      );
      // Here the synthetic nonce doubles as the opaque file key.
      if (old != null) archive.remove(old.nonce);
      archive.write(link.nonce, _caption.codeUnits);
    }

    void reopen() {
      session.close();
      archive.flush();
      session = open();
      archive = _FixtureArchive(folder);
    }

    for (final video in ['a', 'b', 'c', 'd']) {
      choose(video, video);
    }
    reopen();
    choose('b', 'f');
    reopen();
    choose('e', 'e');
    reopen();
    expect(session.database.subtitleChoices.read(key('a'))?.binding, isNull);
    expect(archive.read('a' * 64), isNull);
    expect(archive.read('b' * 64), isNull);
    for (final video in ['b', 'c', 'd', 'e']) {
      final link = session.database.subtitleChoices.read(key(video))!.binding!;
      expect(archive.read(link.nonce), _caption.codeUnits);
    }
  });

  for (final reuse in [false, true]) {
    final mode = reuse ? 'without delivery' : 'without reuse';
    for (final action in ['relock', 'missing grant', 'replace']) {
      test('$action clears a supplied archive $mode', () async {
        final temp = Directory.systemTemp.createTempSync('archive-revoke-');
        addTearDown(() => temp.deleteSync(recursive: true));
        final archive = _FixtureArchive(temp)
          ..write(_digest, _caption.codeUnits);
        archive.flush();
        final db = MemoryDatabase();
        DateTime now() => DateTime.utc(2030);
        _seed(db, now());
        final key = (item: ProgressKey.movie('1'), fingerprint: 'a' * 64);
        final link = (nonce: 'b' * 64, proof: 'c' * 64);
        db.subtitleChoices.save(
          key,
          SubtitleChoice.file(_digest, binding: link),
        );
        final service = _Service(
          OpenSubtitlesSession('synthetic', DateTime.utc(2031)),
        );
        final session = localSession(
          db,
          _Prepared(),
          FakeVaultStore(),
          archive: archive,
          service: service,
          delivery: reuse ? null : service.deliver,
          reuse: reuse,
        );
        addTearDown(session.close);
        final onDemand = XtreamOnDemandSession(
          session.player,
          db,
          session.vault,
          session.origins,
        );
        expect(session.openSubtitleDirectory(onDemand, now), isNotNull);
        expect(archive.files, hasLength(1));
        expect(db.subtitleChoices.read(key)?.binding, link);
        switch (action) {
          case 'relock':
            session.revokeSubtitleAccess();
          case 'missing grant':
            final manager = ManageSubtitleAccount(
              StoredSubtitleAccount(session.vault, now, authenticator: service),
              now,
              onCommit: session.subtitleAccountChanging,
            );
            addTearDown(manager.close);
            expect(await manager.inspect(), isNull);
          case 'replace':
            session.subtitleAccountChanging(true);
            session.subtitleAccountChanging(false);
        }
        expect(db.subtitleChoices.read(key)?.binding, isNull);
        expect(archive.reads, 0);
        expect(archive.files, isEmpty);
        archive.flush();
        expect(_FixtureArchive(temp).files, isEmpty);
      });
    }
  }

  test('a new directory respects pending revocation, changes and shutdown', () {
    final service = _Service(
      OpenSubtitlesSession('synthetic', DateTime.utc(2031)),
    );
    final db = _ArchiveFailure();
    final session = localSession(
      db,
      _Prepared(),
      FakeVaultStore(),
      service: service,
    );
    addTearDown(session.close);
    final onDemand = XtreamOnDemandSession(
      session.player,
      session.database,
      session.vault,
      session.origins,
    );
    SessionSubtitleDirectory? open() =>
        session.openSubtitleDirectory(onDemand, () => DateTime.utc(2030));
    void failedRelock({SessionSubtitleDirectory? closeBeforeRetry}) {
      db.error = DatabaseFailure.busy;
      expect(session.revokeSubtitleAccess, throwsA(DatabaseFailure.busy));
      expect(open(), isNull);
      if (closeBeforeRetry != null) {
        closeBeforeRetry.close();
        expect(closeBeforeRetry.revocationPending, isTrue);
        expect(open(), isNull);
      }
      db.error = null;
      session.revokeSubtitleAccess();
    }

    var revoked = 0;
    db.onRevoke = () => revoked++;
    failedRelock();
    open()!.close();
    failedRelock();
    failedRelock(closeBeforeRetry: open()!);
    expect(revoked, 3);
    expect(open(), isNotNull);
    session.subtitleAccountChanging(true);
    expect(open(), isNull);
    session.subtitleAccountChanging(false);
    expect(open(), isNotNull);
    session.retirePreparedSubtitles();
    session.subtitleAccountChanging(false);
    expect(open(), isNull);
  });

  test('deferred archive cleanup preserves the original relock failure', () {
    final db = _ArchiveFailure()..error = DatabaseFailure.busy;
    final prepared = _Prepared()..failInvalidation = true;
    final session = localSession(
      db,
      prepared,
      FakeVaultStore(),
      archive: _CleanupFailure(),
    );
    addTearDown(session.close);
    final access = ManageProtection(
      SecureProtection(db, session.vault),
      stop: () => session.revokeSubtitleAccess(deferCleanupFailure: true),
    );
    expect(
      access.relock,
      throwsA(
        isA<PinFailure>().having(
          (e) => e.code,
          'PIN storage failure',
          'AC2615',
        ),
      ),
    );
    expect(session.resolveSubtitle, isNull);
    var retries = 0;
    db.error = null;
    db.onRevoke = () => retries++;
    session.retirePreparedSubtitles();
    expect(retries, 1);
  });

  test(
    'archive revocation failures retain save or disconnect stage and cause',
    () async {
      final db = _ArchiveFailure();
      final session = localSession(db, _Prepared(), FakeVaultStore());
      addTearDown(session.close);
      final grant = OpenSubtitlesSession('synthetic-grant', DateTime.utc(2031));
      await session.vault.replace(grant);
      DateTime now() => DateTime.utc(2030);
      final manager = ManageSubtitleAccount(
        StoredSubtitleAccount(
          session.vault,
          now,
          authenticator: _Service(grant),
        ),
        now,
        onCommit: session.subtitleAccountChanging,
      );
      addTearDown(manager.close);
      for (final (cause, suffix) in <(Object, String)>[
        (DatabaseFailure.invalid, '31'),
        (DatabaseFailure.busy, '32'),
        (DatabaseFailure.closed, '33'),
        (DatabaseFailure.finished, '34'),
        (DatabaseFailure.storage, '35'),
        (DatabaseFailure.migration, '36'),
        (StateError('private-marker'), '30'),
      ]) {
        db.error = cause;
        await session.vault.delete(VaultKey.openSubtitles);
        await expectLater(
          manager.inspect(),
          throwsA(
            isA<SubtitleFailure>().having(
              (e) => e.toString(),
              'safe inspection diagnostic',
              'OS1$suffix',
            ),
          ),
        );
        await session.vault.replace(grant);
        expect(await manager.inspect(), grant.expiresAt);
        for (final disconnect in [false, true]) {
          final prefix = disconnect ? 'OS5' : 'OS4';
          await expectLater(
            manager.change(
              login: disconnect
                  ? null
                  : const SubtitleLogin('synthetic-viewer', 'synthetic-input'),
              authorize: () async => null,
              current: () => true,
              committing: () => fail('vault mutation attempted'),
            ),
            throwsA(
              isA<SubtitleFailure>().having(
                (e) => e.toString(),
                'redacted diagnostic',
                '$prefix$suffix',
              ),
            ),
          );
          expect(await session.vault.read(VaultKey.openSubtitles), same(grant));
        }
      }
    },
  );

  testWidgets('an interrupted vault reset cannot reuse prepared subtitles', (
    tester,
  ) async {
    final source = _Prepared()..files[_digest] = _caption.codeUnits;
    final db = MemoryDatabase()..markResetPending();
    final store = FakeVaultStore()..failure = VaultFailure.inaccessible;
    final folder = Directory.systemTemp.createTempSync('subtitle-reset-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final archive = _FixtureArchive(folder)
      ..write('a' * 64, _caption.codeUnits);
    final session = localSession(db, source, store, archive: archive);
    await tester.pumpWidget(
      GcApp(
        home: SignedInLibrary(
          now: () => DateTime.utc(2030),
          openSession: () => session,
        ),
      ),
    );
    await tester.pump();
    expect(db.resetPending, isTrue);
    expect(find.text('Retry reset'), findsOneWidget);
    expect(source.files, isEmpty);
    expect(archive.files, isEmpty);
    expect(session.resolveSubtitle, isNull);
    store.failure = null;
    await tester.tap(find.text('Retry reset'));
    await tester.pump();
    expect(db.resetPending, isFalse);
    await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
    await tester.pumpAndSettle();
  });

  test('a nested account change retires an in-flight local lookup', () {
    final source = _Prepared()..files[_digest] = _caption.codeUnits;
    final db = MemoryDatabase();
    final session = localSession(db, source, FakeVaultStore());
    final resolve = session.resolveSubtitle!;
    source.beforeReturn = () {
      session.subtitleAccountChanging(true);
      session.subtitleAccountChanging(false);
    };
    expect(
      () => resolve(_digest),
      throwsA(SubtitleSearchProblem.lookupRevoked),
    );
    expect(source.files, isEmpty);
    source.beforeReturn = () => throw SubtitleSearchProblem.sourceRetired;
    expect(() => resolve(_digest), throwsA(SubtitleSearchProblem.fileRead));
    source.failInvalidation = true;
    session.close();
    expect(db.beginCatalogue, throwsA(DatabaseFailure.closed));
    expect(
      () => resolve(_digest),
      throwsA(SubtitleSearchProblem.sourceRetired),
    );
    expect(source.reads, [_digest, _digest]);
  });

  for (final tv in [false, true]) {
    final mode = tv ? 'tv' : 'desktop';
    testWidgets('$mode public playback retires subtitle access on expiry', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      final controls = _Controls(tester, tv);
      final tap = controls.tap;
      var now = DateTime.utc(2030);
      final service = _Service(
        OpenSubtitlesSession(
          'synthetic-grant',
          now.add(const Duration(hours: 1)),
        ),
      );
      final db = MemoryDatabase();
      _seed(db, now);
      final store = FakeVaultStore(), account = VaultAccount.generate();
      final handle = store.open(account);
      await handle.replace(
        ProviderCredentials(
          'https://fixture.invalid',
          'provider-name',
          'provider-input',
        ),
      );
      await handle.replace(service.grant);
      handle.close();
      final prepared = _Prepared(), archive = OrderedSubtitleArchive();
      final session = localSession(
        db,
        prepared,
        store,
        account: account,
        archive: archive,
        service: service,
        delivery: service.deliver,
        reuse: true,
      );
      final player = session.player as ScriptedPlayer;
      void lifecycle(AppLifecycleState state) =>
          tester.binding.handleAppLifecycleStateChanged(state);
      lifecycle(AppLifecycleState.resumed);
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: SignedInLibrary(
            keepPlayingWhenHidden: true,
            video: (_) => const GcStatus(message: 'Synthetic picture'),
            now: () => now,
            openSession: () => session,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tap(tv ? 'Series' : 'Movies');
      await tap('Orbit');
      if (tv) {
        await tap('Season 1');
        await tap('Episode 2 · Eclipse');
      }
      await tap(tv ? 'Play episode' : 'Play');
      final pending = service.pending = Completer<List<SubtitleFile>>();
      await controls.openOptions();
      await tap('Audio and subtitles');
      await tap('Search OpenSubtitles');
      await controls.activate();
      expect(service.queries, hasLength(1));
      final key = (item: ProgressKey.movie('2'), fingerprint: 'a' * 64);
      final binding = (nonce: 'b' * 64, proof: 'c' * 64);
      expect(
        db.subtitleChoices.save(
          key,
          SubtitleChoice.file(_digest, binding: binding),
        ),
        isTrue,
      );
      archive.write('d' * 64, _caption.codeUnits);
      prepared.files[_digest] = _caption.codeUnits;
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      await tester.pump();
      expect(db.subtitleChoices.archiveSample(), binding);
      expect(service.cancellations, 0);
      now = now.add(const Duration(minutes: 5));
      // A suspended process can wake before its expiry timer has fired.
      lifecycle(AppLifecycleState.inactive);
      await tester.pump();
      expect(service.cancellations, 1);
      expect(db.subtitleChoices.archiveSample(), isNull);
      expect(archive.snapshot, isEmpty);
      expect(prepared.files, isEmpty);
      pending.complete([SubtitleFile(service.queries.single)]);
      lifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Choose file 1'), findsNothing);
      expect(find.textContaining('(OS606)'), findsOneWidget);
      expect(player.commands, ['open']);
      expect(player.seeks, isEmpty);
      await controls.capture('expired-access', 'Search');
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      await tester.pumpAndSettle();
    });

    for (final disconnect in [false, true]) {
      final stage = disconnect ? 'disconnect' : 'save';
      testWidgets(
        '$mode archive failure before $stage keeps the account unchanged',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = tv
              ? const Size(1280, 720)
              : const Size(1024, 768);
          addTearDown(tester.view.reset);
          final controls = _Controls(tester, tv);
          final db = _ArchiveFailure();
          final session = localSession(db, _Prepared(), FakeVaultStore());
          addTearDown(session.close);
          final grant = OpenSubtitlesSession(
            'synthetic-grant',
            DateTime.utc(2031),
          );
          if (disconnect) await session.vault.replace(grant);
          DateTime now() => DateTime.utc(2030);
          final manager = ManageSubtitleAccount(
            StoredSubtitleAccount(
              session.vault,
              now,
              authenticator: _Service(grant),
            ),
            now,
            onCommit: session.subtitleAccountChanging,
          );
          addTearDown(manager.close);
          await tester.pumpWidget(
            GcApp(
              tv: tv,
              home: GcPage(
                title: 'Settings',
                body: SubtitleSettings(
                  account: manager,
                  guard: () =>
                      () => true,
                  authorize: (_) async => null,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await controls.tap('OpenSubtitles account');
          await controls.tap(
            disconnect ? 'Disconnect' : 'Connect OpenSubtitles',
          );
          if (!disconnect) {
            await tester.enterText(
              find.byType(GcTextField).first,
              'synthetic-viewer',
            );
            await tester.enterText(
              find.byType(GcPasswordField).first,
              'synthetic-input',
            );
            await tester.pump();
          }
          db.error = disconnect
              ? DatabaseFailure.busy
              : StateError('private-marker');
          await controls.tap(disconnect ? 'Remove session' : 'Connect');
          final message = disconnect
              ? 'Account unchanged. Try again shortly. (OS532)'
              : 'Account unchanged. Reopen Guidecast and retry. (OS430)';
          expect(find.textContaining(message).hitTestable(), findsOneWidget);
          final first = disconnect
              ? tester
                    .widget<GcPasswordField>(find.byType(GcPasswordField).first)
                    .focusNode
              : tester
                    .widget<GcTextField>(find.byType(GcTextField).first)
                    .focusNode;
          expect(first!.hasFocus, isTrue);
          await controls.capture('archive-$stage', null);
          await controls.back();
          db.error = null;
          expect(await manager.inspect(), disconnect ? grant.expiresAt : null);
        },
      );
    }
    testWidgets(
      '$mode signed-in replay restores the exact confirmed download after restart',
      (tester) => _replay(tester, tv),
    );
    testWidgets('$mode Settings grant authorizes the active subtitle search', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      var now = DateTime.utc(2030);
      final service = _Service(
        OpenSubtitlesSession(
          'synthetic-grant',
          now.add(const Duration(hours: 1)),
        ),
      );
      final store = FakeVaultStore(), account = VaultAccount.generate();
      final handle = store.open(account);
      addTearDown(handle.close);
      final provider = ProviderCredentials(
        'https://fixture.invalid',
        'provider-name',
        'provider-input',
      );
      await handle.replace(provider);
      final db = MemoryDatabase();
      _seed(db, now);
      final network = FakeNetworkTransport(
        (_, _) => throw NetworkFailure.offline,
      );
      final player = ScriptedPlayer();
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: SignedInLibrary(
            video: (_) => const GcStatus(message: 'Synthetic picture'),
            now: () => now,
            deviceLanguage: () => 'it',
            editor: EditAccount(
              XtreamAccounts(
                handle,
                (_) => throw NetworkFailure.offline,
                now: () => now,
              ),
            ),
            openSession: () => GuidecastSession(
              OriginPolicy(),
              account: account,
              databasePath: 'unused',
              openDatabase: (_) => db,
              openVault: store.open,
              subtitleAuthenticator: service,
              subtitleSearch: service.search,
              subtitleDelivery: service.deliver,
              createPlayer: (_) => player,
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
      final controls = _Controls(tester, tv);
      final tap = controls.tap;
      final activate = controls.activate;
      final capture = controls.capture;

      await tap('Settings');
      final settings = tester.widget<SubtitleSettings>(
        find.byType(SubtitleSettings),
      );
      await tap('OpenSubtitles account');
      await tap('Connect OpenSubtitles');
      await tester.enterText(
        find
            .descendant(
              of: find.byType(GcPage).last,
              matching: find.byType(GcTextField),
            )
            .first,
        'synthetic-viewer',
      );
      await tester.enterText(
        find
            .descendant(
              of: find.byType(GcPage).last,
              matching: find.byType(GcPasswordField),
            )
            .first,
        'synthetic-input',
      );
      await tester.pump();
      await tap('Connect');
      expect(find.text('Session saved on this device.'), findsOneWidget);
      await tap('Close');
      await tap(tv ? 'Series' : 'Movies');
      await tap('Orbit');
      if (tv) {
        await tap('Season 1');
        await tap('Episode 2 · Eclipse');
      }
      await tap(tv ? 'Play episode' : 'Play');
      await controls.openOptions();
      await tap('Audio and subtitles');
      await tap('Search OpenSubtitles');
      expect(service.queries, isEmpty);
      store.failure = VaultFailure.denied;
      await activate();
      expect(
        find
            .textContaining(
              'Allow secure storage access and search again. (OS622)',
            )
            .hitTestable(),
        findsOneWidget,
      );
      expect(service.queries, isEmpty);
      await capture('denied', 'Search');

      store.failure = VaultFailure.invalid;
      await activate();
      expect(
        find
            .textContaining(
              'Reconnect or disconnect OpenSubtitles in Settings. (OS624)',
            )
            .hitTestable(),
        findsOneWidget,
      );
      expect(service.queries, isEmpty);
      await capture('invalid', 'Search');

      store.failure = null;
      await activate();
      final query = service.queries.single;
      expect(query.title, 'Orbit');
      expect(query.language, 'it');
      expect(query.year, tv ? null : 2024);
      expect(find.textContaining('Earlier version'), findsNothing);
      expect(find.text('Choose file 2'), findsNothing);
      expect(query.media, tv ? SubtitleMedia.episode : SubtitleMedia.movie);
      expect(query.number, tv ? (1, 2) : null);
      expect(query.episodeTitle, tv ? 'Eclipse' : null);
      expect(query.feedLabel, isNull);
      expect(query.movieId, isNull);
      expect(query.seriesId, isNull);
      expect(query.episodeId, isNull);
      expect(find.textContaining('Festival cut').hitTestable(), findsOneWidget);
      await capture('match', 'Choose file 1');

      expect(service.chosen, isEmpty);
      if (tv) {
        await activate();
      } else {
        await tap('Choose file 1');
      }
      expect(service.chosen.single, same(service.match));
      expect(find.text('Downloading subtitles…').hitTestable(), findsOneWidget);
      await capture('download', 'Cancel download');
      final first = service.chunks;
      await activate();
      expect(service.aborted, 1);
      first.addError(StateError('synthetic-grant'));
      unawaited(first.close());

      await activate();
      await activate();
      service.chunks.addError(SubtitleFetchFailure.quota);
      unawaited(service.chunks.close());
      await tester.pumpAndSettle();
      expect(
        find
            .textContaining('Download limit reached. Try again later. (OS711)')
            .hitTestable(),
        findsOneWidget,
      );
      await capture('quota', 'Search');
      await activate();
      await activate();
      expect(service.chosen, hasLength(3));
      expect(service.chosen.last, same(service.match));
      player.advance(const Duration(seconds: 4));
      service.chunks.add(
        '1\n00:00:01,000 --> 00:00:09,000\nFestival\n'.codeUnits,
      );
      unawaited(service.chunks.close());
      await tester.pumpAndSettle();
      expect(find.text('Cancel download'), findsNothing);
      expect(player.commands, ['open']);
      expect(player.seeks, isEmpty);
      await controls.openOptions();
      await tap('Audio and subtitles');
      final selection = find.widgetWithText(GcButton, 'Subtitle 2');
      expect(tester.widget<GcButton>(selection).selected, isTrue);
      await capture('attached', 'Audio 1');
      await tap('Search OpenSubtitles');
      expect(service.queries, hasLength(3));

      Future<Completer<List<SubtitleFile>>> begin() async {
        final reply = service.pending = Completer<List<SubtitleFile>>();
        await tester.tap(find.widgetWithText(GcButton, 'Search'));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('Cancel search'), findsOneWidget);
        return reply;
      }

      // The search deadline is longer than the remaining grant lifetime.
      // Expiry must release the view even if the adapter never replies.
      now = service.grant.expiresAt.subtract(const Duration(seconds: 2));
      final expired = await begin();
      now = service.grant.expiresAt;
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(service.cancellations, 1);
      expired.complete([SubtitleFile(query)]);
      await tester.pumpAndSettle();
      expect(
        find
            .textContaining('Reconnect OpenSubtitles in Settings. (OS608)')
            .hitTestable(),
        findsOneWidget,
      );
      expect(find.text('Choose file 1'), findsNothing);
      await capture('expired', 'Search');
      await activate();
      expect(service.queries, hasLength(4));

      Future<void> renew() => handle.replace(
        OpenSubtitlesSession(
          service.grant.token,
          now.add(const Duration(hours: 1)),
        ),
      );
      // An offer can outlive sign-in without ever starting a download.
      await renew();
      service.pending = null;
      await activate();
      expect(find.text('Choose file 1').hitTestable(), findsOneWidget);
      now = now.add(const Duration(hours: 1));
      await activate();
      expect(service.chosen, hasLength(3));
      expect(
        find
            .text(
              'Sign-in expired. Reconnect OpenSubtitles in Settings, then search again and choose a file. (OS710)',
            )
            .hitTestable(),
        findsOneWidget,
      );
      await capture('choice-expired', 'Search');

      await renew();
      final removed = await begin();
      // Simulate a concurrent Settings change through the host's own account
      // and PIN guard while a request is waiting for a service response.
      await settings.account.change(
        login: null,
        authorize: () => settings.authorize(''),
        current: settings.guard(),
        committing: () {},
      );
      await tester.pumpAndSettle();
      expect(service.cancellations, 2);
      removed.completeError(StateError('synthetic-grant'));
      await tester.pumpAndSettle();
      expect(
        find
            .textContaining('Check Settings and search again. (OS614)')
            .hitTestable(),
        findsOneWidget,
      );
      await capture('changed', 'Search');
      await activate();
      expect(
        find
            .textContaining(
              'Connect OpenSubtitles in Settings, then search again. (OS613)',
            )
            .hitTestable(),
        findsOneWidget,
      );
      expect(service.queries, hasLength(6));
      await capture('missing', 'Search');

      await renew();
      final late = await begin();
      expect(service.queries, hasLength(7));
      expect(player.commands, ['open']);
      expect(await handle.read(VaultKey.login), same(provider));
      expect(network.requests, 0);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      await tester.pumpAndSettle();
      expect(service.cancellations, 3);
      late.completeError(StateError('synthetic-grant'));
      await tester.pumpAndSettle();
      expect(player.commands, ['open', 'stop']);
      expect(tester.takeException(), isNull);
    });
  }
}

void _seed(LocalDatabase db, DateTime now, {String? detailYear}) {
  for (final kind in LibraryKind.values) {
    db.beginSection(kind)
      ..stage([
        GroupRow('g', 'Group'),
        ListingRow(
          '1',
          'Orbit',
          groups: ['g'],
          year: '2024-02-29',
          format: kind == LibraryKind.movies ? 'mp4' : null,
        ),
        if (kind == LibraryKind.movies)
          ListingRow('2', 'Solstice', groups: ['g'], format: 'mp4'),
      ])
      ..commit(success: now);
  }
  db.cacheMovie(
    '1',
    'Orbit',
    TitleExtras(summary: 'Summary', year: detailYear),
  );
  db.cacheMovie('2', 'Solstice', TitleExtras(summary: 'Summary'));
  db.cacheEpisodes('1', 'Orbit', [
    EpisodeRow('2', 'Eclipse', season: 1, number: 2, format: 'mkv'),
    EpisodeRow('3', 'Solstice', season: 1, number: 3, format: 'mkv'),
  ]);
  db.beginGuide(GuideSource.provider)
    ..stage([
      GuideStation('a'),
      GuideInterval('a', now, now.add(const Duration(hours: 1)), 'Bulletin'),
    ])
    ..commit(now);
}

final class _Controls {
  _Controls(this.tester, this.tv);
  final WidgetTester tester;
  final bool tv;
  String get mode => tv ? 'tv' : 'desktop';
  Future<void> tap(String label) async {
    final target = find.byTooltip(label).evaluate().isNotEmpty
        ? find.byTooltip(label).first
        : find.text(label).last;
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> openOptions() async {
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
  }

  Future<void> activate() async {
    await tester.sendKeyEvent(
      tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
    );
    await tester.pumpAndSettle();
  }

  Future<void> capture(String stage, String? focused) async {
    if (focused != null) {
      final button = find.widgetWithText(GcButton, focused);
      expect(tester.widget<GcButton>(button).focusNode!.hasFocus, isTrue);
    }
    for (final marker in [
      'private-marker',
      'provider-name',
      'provider-input',
      'fixture.invalid',
      'synthetic-input',
      'synthetic-viewer',
      'synthetic-grant',
      _digest,
      _alternate,
    ]) {
      expect(find.textContaining(marker), findsNothing);
      expect(find.bySemanticsLabel(RegExp(marker)), findsNothing);
    }
    final folder = Platform.environment['GUIDECAST_EVIDENCE'];
    if (folder == null) return;
    final shot = captureImage(tester.element(find.byType(GcApp)));
    await tester.runAsync(() async {
      final image = await shot;
      final data = await image.toByteData();
      image.dispose();
      await File('$folder/$mode-binding-$stage.rgba.gz')
          .writeAsBytes(gzip.encode(data!.buffer.asUint8List()));
    });
  }

  Future<void> back() async {
    if (tv) {
      await tester.binding.handlePopRoute();
    } else {
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    }
    await tester.pumpAndSettle();
  }
}

const _caption = '1\n00:00:01,000 --> 00:00:09,000\nFestival\n';
const _other = '1\n00:00:01,000 --> 00:00:09,000\nAlternate\n';
const _digest =
    '7eee107f2da7867af2fb4932d51ebee8dd95cecf2169ddb0e71c7fdf94466b3a';
const _alternate =
    'b1905aaf69e56916785e1a6d111c13e8528265ffc66fd9da746578c2bc3afbe1';

// Synthetic files only. Exercise a fresh archive and a real filesystem
// boundary between sessions, with no file I/O inside playback callbacks.
final class _FixtureArchive implements SubtitleArchive {
  _FixtureArchive(this.folder) {
    folder.createSync();
    // Filesystems need not return entries in order of creation.
    final disk = folder.listSync(followLinks: false).whereType<File>().toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    if (disk.length > SubtitleChoices.archiveLimit) {
      throw SubtitleSearchProblem.fileRead;
    }
    _cache = OrderedSubtitleArchive(
      disk.map((file) {
        final name = file.uri.pathSegments.last.split('-');
        if (name.length != 2 || file.lengthSync() > SubtitleDocument.maxBytes) {
          throw SubtitleSearchProblem.fileRead;
        }
        return SubtitleArchiveEntry(
          order: int.tryParse(name.first) ?? -1,
          slot: name.last,
          bytes: file.readAsBytesSync(),
        );
      }).toList(),
    );
  }

  final Directory folder;
  late final OrderedSubtitleArchive _cache;
  Map<String, List<int>> get files => {
    for (final entry in _cache.snapshot) entry.slot: entry.bytes,
  };
  int reads = 0;

  @override
  List<int>? read(String slot) {
    reads++;
    return _cache.read(slot);
  }

  @override
  void write(String slot, List<int> bytes) => _cache.write(slot, bytes);

  @override
  void remove(String slot) => _cache.remove(slot);
  @override
  void clear() => _cache.clear();

  void flush() {
    for (final file in folder.listSync(followLinks: false).whereType<File>()) {
      file.deleteSync();
    }
    for (final entry in _cache.snapshot) {
      File('${folder.path}/${entry.order}-${entry.slot}')
          .writeAsBytesSync(entry.bytes, flush: true);
    }
  }
}

final class _Prepared implements PreparedSubtitleSource {
  final files = <String, List<int>>{};
  final reads = <String>[];
  bool failRead = false, failInvalidation = false;
  void Function()? beforeReturn;
  @override
  List<int>? resolve(String digest) {
    reads.add(digest);
    if (failRead) throw StateError('synthetic-grant');
    final bytes = files[digest];
    beforeReturn?.call();
    return bytes;
  }

  @override
  void invalidate() {
    if (failInvalidation) throw StateError('synthetic-grant');
    files.clear();
  }
}

/// Starts every tune with the same embedded track and no timing adjustment.
/// Only playback can restore a file or offset.
final class _Player extends SessionPlayer
    implements SubtitleTiming, SubtitleAttachment, SubtitleIdentity {
  late Tune tune;
  late TracksChanged snapshot;
  final files = <int, String>{};
  String? get attached => files[snapshot.subtitle];
  String video = 'a' * 64;
  Duration offset = Duration.zero;
  final seeks = <Duration>[];
  int opens = 0;

  @override
  void load(Tune tune, MediaSource source) {
    this.tune = tune;
    opens++;
    files.clear();
    publish(
      VideoChanged(tune.generation, (
        codec: VideoEncoding.h264,
        width: 1280,
        height: 720,
        fps: 24,
      )),
    );
    setTrack(TrackKind.subtitle, 1);
    publish(PhaseChanged(tune.generation, PlaybackPhase.playing));
  }

  @override
  void setTrack(TrackKind kind, int? id) {
    offset = Duration.zero;
    publish(
      snapshot = TracksChanged(
        tune.generation,
        (
          seek: true,
          hardwareDecoding: false,
          audio: const [1],
          subtitles: [1, ...files.keys],
        ),
        1,
        id,
        videoFingerprint: video,
        subtitleFingerprint: files[id],
        attachedSubtitles: Map.unmodifiable(files),
      ),
    );
  }

  @override
  String subtitleFileDigest(SubtitleDocument file) =>
      switch (String.fromCharCodes(file.bytes)) {
        _caption => _digest,
        _other => _alternate,
        _ => throw StateError('Unexpected file'),
      };

  @override
  void attachSubtitle(
    SubtitleDocument file, {
    required TracksChanged expected,
  }) {
    expect(expected, same(snapshot));
    final digest = subtitleFileDigest(file);
    final id =
        files.entries
            .where((entry) => entry.value == digest)
            .firstOrNull
            ?.key ??
        files.length + 2;
    files[id] = digest;
    setTrack(TrackKind.subtitle, id);
  }

  @override
  Duration subtitleOffset({required TracksChanged expected}) {
    expect(expected, same(snapshot));
    return offset;
  }

  @override
  void setSubtitleOffset(Duration value, {required TracksChanged expected}) {
    expect(expected, same(snapshot));
    offset = value;
  }

  void advance(Duration position) =>
      publish(PositionChanged(tune.generation, position));
  @override
  void setPosition(Duration position) {
    seeks.add(position);
    advance(position);
  }

  @override
  void setPaused(bool value) => fail('Unexpected pause');
  @override
  void release() {}
}

Future<void> _replay(WidgetTester tester, bool tv) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = tv ? const Size(1280, 720) : const Size(1024, 768);
  addTearDown(tester.view.reset);
  final controls = _Controls(tester, tv);
  final tap = controls.tap;
  final now = DateTime.utc(2030);
  final service = _Service(
    OpenSubtitlesSession('synthetic-grant', now.add(const Duration(hours: 1))),
  );
  final store = FakeVaultStore(), account = VaultAccount.generate();
  final handle = store.open(account);
  addTearDown(handle.close);
  await handle.replace(
    ProviderCredentials(
      'https://fixture.invalid',
      'provider-name',
      'provider-input',
    ),
  );
  await handle.replace(service.grant);
  final directory = Directory.systemTemp.createTempSync('subtitle-replay-');
  addTearDown(() => directory.deleteSync(recursive: true));
  final path = '${directory.path}/library.sqlite';
  final network = FakeNetworkTransport((_, _) => throw NetworkFailure.offline);
  late _Player player;
  late _Prepared prepared;
  late GuidecastSession session;
  late SubtitleSettings settings;

  _FixtureArchive? archive;
  Future<void> open({bool reuseDownloads = false}) async {
    archive = reuseDownloads
        ? _FixtureArchive(Directory('${directory.path}/private'))
        : null;
    player = _Player();
    prepared = _Prepared();
    session = GuidecastSession(
      OriginPolicy(),
      account: account,
      databasePath: path,
      openVault: store.open,
      subtitleAuthenticator: service,
      subtitleSearch: service.search,
      subtitleDelivery: service.deliver,
      preparedSubtitles: prepared,
      reuseSubtitleDownloads: reuseDownloads,
      subtitleArchive: archive,
      createPlayer: (_) => player,
      connect: (policy) =>
          ScopedNetworkClient(network, policy, NetworkLimits(maxRetries: 0)),
    );
    _seed(session.database, now, detailYear: '2023');
    await tester.pumpWidget(
      GcApp(
        tv: tv,
        home: SignedInLibrary(
          video: (_) => const GcStatus(message: 'Synthetic picture'),
          now: () => now,
          editor: EditAccount(
            XtreamAccounts(
              handle,
              (_) => throw NetworkFailure.offline,
              now: () => now,
            ),
          ),
          openSession: () => session,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tap('Settings');
    settings = tester.widget<SubtitleSettings>(find.byType(SubtitleSettings));
    await tap(tv ? 'Series' : 'Movies');
    await tap('Orbit');
    if (tv) {
      await tap('Season 1');
      await tap('Episode 2 · Eclipse');
    }
  }

  Future<void> close() async {
    await tester.pumpWidget(
      const GcApp(
        key: ValueKey('closed'),
        home: GcStatus(message: 'Closed'),
      ),
    );
    await tester.pumpAndSettle();
    expect(session.resolveSubtitle, isNull);
    archive?.flush();
  }

  final play = tv ? 'Play episode' : 'Play';
  Future<void> tracks(
    String selected,
    String stage, {
    String focus = 'Audio 1',
  }) async {
    await controls.openOptions();
    await tap('Audio and subtitles');
    expect(
      tester.widget<GcButton>(find.widgetWithText(GcButton, selected)).selected,
      isTrue,
    );
    await controls.capture(stage, focus);
  }

  Future<void> choose(String caption) async {
    await controls.openOptions();
    await tap('Audio and subtitles');
    await tap('Search OpenSubtitles');
    await controls.activate();
    expect(service.queries.last.year, tv ? null : 2023);
    await controls.activate();
    expect(service.chosen.last, same(service.match));
    service.chunks.add(caption.codeUnits);
    unawaited(service.chunks.close());
    await tester.pumpAndSettle();
  }

  Future<void> leave() async {
    for (var i = 0; i < 4 && player.tune.active; i++) {
      await controls.back();
    }
    expect(player.tune.active, isFalse);
  }

  Future<void> change(SubtitleLogin? login) async {
    final resolve = session.resolveSubtitle!;
    SubtitleSearchProblem? failure;
    await settings.account.change(
      login: login,
      authorize: () => settings.authorize(''),
      current: settings.guard(),
      committing: () {
        // The source is blocked before the vault mutation starts.
        try {
          resolve(_digest);
        } on SubtitleSearchProblem catch (problem) {
          failure = problem;
        }
      },
    );
    expect(
      failure,
      prepared.failInvalidation
          ? SubtitleSearchProblem.sourceRetired
          : SubtitleSearchProblem.lookupRevoked,
    );
  }

  await open(reuseDownloads: true);
  await tap(play);
  await choose(_caption);
  expect(player.attached, _digest);
  await controls.openOptions();
  await tap('Subtitle timing');
  await controls.activate();
  const earlier = Duration(milliseconds: -100);
  expect(player.offset, earlier);
  const position = Duration(seconds: 24);
  player.advance(position);
  await tester.pumpAndSettle();
  await leave();
  // No fixture file is prepared for a same-session resume. Only the
  // original, confirmed download can supply the selected caption.
  expect(prepared.files, isEmpty);
  await tap(tv ? 'Episode 2 · Eclipse' : 'Orbit');
  await tap('Resume from 00:24');
  expect(player.opens, 2);
  expect(player.seeks, [position]);
  expect(player.attached, _digest);
  expect(player.offset, earlier);
  expect(prepared.reads, isEmpty);
  expect(service.chosen, hasLength(1));
  await tracks('Subtitle 2', 'session-replay');
  await leave();
  final oldResolver = session.resolveSubtitle!;
  await close();
  expect(prepared.files, isEmpty);
  expect(
    () => oldResolver(_digest),
    throwsA(SubtitleSearchProblem.sourceRetired),
  );

  // Continue with new SQLite, vault, archive and player handles after
  // refreshing the catalogue. No fixture or service prepares a second file.
  await open(reuseDownloads: true);
  expect(prepared.files, isEmpty);
  expect(archive!.files.values.single, _caption.codeUnits);
  await tap('Resume from 00:24');
  expect(player.seeks, [position]);
  expect(prepared.reads, isEmpty);
  expect(archive!.reads, 1);
  expect(service.chosen, hasLength(1));
  expect(player.attached, _digest);
  expect(player.offset, earlier);
  await tracks('Subtitle 2', 'restored');
  await controls.back();
  await tap('Subtitle timing');
  expect(find.textContaining('-0.1 s · Earlier').hitTestable(), findsOneWidget);
  await controls.capture('timing', 'Earlier');
  await leave();
  Future<void> replay(String label) async {
    await tap(tv ? 'Episode 2 · Eclipse' : 'Orbit');
    await tap(label);
  }

  await replay('Start over');
  expect(player.seeks, [position]);
  expect(archive!.reads, 2);
  expect(player.attached, _digest);
  expect(player.offset, earlier);
  await leave();

  // A different item with the same video and the same item with a
  // different video must both start on the embedded track.
  await tap(tv ? 'Episode 3 · Solstice' : 'Solstice');
  await tap(play);
  expect(player.attached, isNull);
  expect(player.offset, Duration.zero);
  expect(archive!.reads, 2);
  await leave();

  player.video = 'b' * 64;
  await replay(play);
  expect(player.attached, isNull);
  expect(player.offset, Duration.zero);
  expect(archive!.reads, 2);
  await leave();
  player.video = 'a' * 64;

  // A remains listed after selecting B or Off. Reselecting A must issue
  // a fresh link and recover A’s timing both now and on a new launch.
  await replay(play);
  final oldSlot = archive!.files.keys.single;
  if (tv) {
    await choose(_other);
    expect(player.offset, Duration.zero);
    await tracks('Subtitle 3', 'before-reselect');
  } else {
    await tracks('Subtitle 2', 'before-off');
    await tap('Subtitles off');
    expect(player.offset, Duration.zero);
    if (find.text('Subtitle 2').evaluate().isEmpty) {
      await tracks('Subtitles off', 'before-reselect');
    }
  }
  expect(archive!.files.containsKey(oldSlot), isFalse);
  await tap('Subtitle 2');
  expect(player.attached, _digest);
  expect(player.offset, earlier);
  expect(archive!.files.keys.single, isNot(oldSlot));
  await leave();
  await close();
  await open(reuseDownloads: true);
  await tap(play);
  expect(player.attached, _digest);
  expect(player.offset, earlier);
  expect(archive!.files.values.single, _caption.codeUnits);
  await tracks('Subtitle 2', 'reselected');
  await leave();
  // Observe loss through Settings on a launch without archive access.
  // Even a later launch with the original grant and files must not replay.
  await close();
  await open();
  expect(await settings.account.inspect(), service.grant.expiresAt);
  expect(session.database.subtitleChoices.archiveSample(), isNotNull);
  if (tv) {
    await handle.replace(OpenSubtitlesSession('synthetic-expired', now));
    expect(await settings.account.inspect(), now);
  } else {
    await handle.delete(VaultKey.openSubtitles);
    expect(await settings.account.inspect(), isNull);
  }
  expect(session.database.subtitleChoices.archiveSample(), isNull);
  await close();
  await handle.replace(service.grant);
  await open(reuseDownloads: true);
  expect(archive!.files.values.single, _caption.codeUnits);
  await tap(play);
  expect(player.attached, isNull);
  expect(archive!.reads, 0);
  expect(service.chosen, hasLength(tv ? 2 : 1));
  await choose(_caption);
  await leave();
  final transfers = tv ? 3 : 2;
  // Replacing even an identical grant retires the old prepared files.
  await change(const SubtitleLogin('synthetic-viewer', 'synthetic-input'));
  expect(prepared.files, isEmpty);
  expect(archive!.files, isEmpty);
  await close();
  // Also exercise the independent prepared-source recovery paths.
  await open();
  const unreadable =
      'Could not retrieve the selected file. Search again. (OS819)';
  for (final (stage, message) in [
    (
      'missing-file',
      'The selected subtitle file is unavailable. Search again. (OS818)',
    ),
    ('changed-file', 'Saved subtitles changed. Search again. (OS822)'),
    ('unreadable-file', unreadable),
  ]) {
    prepared.failRead = stage == 'unreadable-file';
    final before = player.opens;
    if (stage == 'missing-file') {
      await tap(play);
    } else {
      await replay(play);
    }
    expect(player.opens, before + 1);
    expect(player.attached, isNull);
    expect(player.offset, Duration.zero);
    expect(find.textContaining(message).hitTestable(), findsOneWidget);
    await tracks('Subtitle 1', stage, focus: 'Search OpenSubtitles');
    await leave();
    prepared.files[_digest] = _other.codeUnits;
  }
  prepared.failRead = false;
  expect(prepared.reads, List.filled(3, _digest));
  prepared.beforeReturn = () {
    session.subtitleAccountChanging(true);
    session.subtitleAccountChanging(false);
  };
  await replay(play);
  expect(player.attached, isNull);
  expect(
    find
        .textContaining(
          'Subtitle account changed. Check Settings and search again. (OS832)',
        )
        .hitTestable(),
    findsOneWidget,
  );
  await tracks('Subtitle 1', 'revoked-lookup', focus: 'Search OpenSubtitles');
  await leave();
  prepared.beforeReturn = null;
  expect(service.queries, hasLength(transfers));
  expect(service.chosen, hasLength(transfers));

  prepared.files[_digest] = _caption.codeUnits;
  await replay(play);
  await choose(_other);
  expect(player.attached, _alternate);
  expect(player.offset, Duration.zero);
  prepared.files[_alternate] = _other.codeUnits;
  await leave();
  await replay(play);
  expect(prepared.reads.last, _alternate);
  expect(player.attached, _alternate);
  await tracks('Subtitle 2', 'replacement');
  await tap('Subtitles off');
  await leave();
  final count = prepared.reads.length;
  await replay(play);
  expect(player.snapshot.subtitle, isNull);
  expect(prepared.reads, hasLength(count));
  await tracks('Subtitles off', 'off');
  expect(service.queries, hasLength(transfers + 1));
  expect(service.chosen, hasLength(transfers + 1));
  expect(network.requests, 0);
  await leave();

  // Disconnect must succeed even if the source cannot invalidate. The
  // original callback must never be able to return the stale bytes again.
  await replay(play);
  await choose(_caption);
  await leave();
  prepared.failInvalidation = true;
  final calls = prepared.reads.length;
  await change(null);
  expect(await settings.account.inspect(), isNull);
  expect(prepared.files[_digest], _caption.codeUnits);
  expect(session.resolveSubtitle, isNull);
  await replay(play);
  expect(player.attached, isNull);
  expect(prepared.reads, hasLength(calls));
  expect(
    find
        .textContaining(
          'Saved subtitles disabled. Reopen Guidecast and check OpenSubtitles in Settings. (OS833)',
        )
        .hitTestable(),
    findsOneWidget,
  );
  await tracks('Subtitle 1', 'retired-source', focus: 'Search OpenSubtitles');
  expect(service.queries, hasLength(transfers + 2));
  expect(service.chosen, hasLength(transfers + 2));
  expect(network.requests, 0);
  await leave();
  await close();
  expect(tester.takeException(), isNull);
}
