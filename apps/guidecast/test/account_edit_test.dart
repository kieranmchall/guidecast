import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:account_application/account_application.dart';
import 'package:account_data/account_data.dart';
import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/main.dart' show GuidecastRoot;
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_mpv/player_mpv.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

Future<ByteData> font(String name) async {
  final file = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
  );
  return ByteData.sublistView(await file.readAsBytes());
}

final class _InterruptedCleanup implements CredentialVault {
  _InterruptedCleanup(this.vault, this.store);
  final CredentialVault vault;
  final FakeVaultStore store;
  bool first = true;
  @override
  Future<void> clear() async {
    if (first) store.failure = VaultFailure.denied;
    first = false;
    try {
      await vault.clear();
    } finally {
      store.failure = null;
    }
  }

  @override
  void close() => vault.close();
  @override
  Future<void> delete(VaultKey<VaultSecret> key) => vault.delete(key);
  @override
  Future<T> read<T extends VaultSecret>(VaultKey<T> key) => vault.read(key);
  @override
  Future<void> replace(VaultSecret candidate) => vault.replace(candidate);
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
    testWidgets('$platform edit, verify, replace a library and sign out', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      final now = DateTime.utc(2026, 12, 18);
      final account = VaultAccount.generate();
      final vault = FakeVaultStore();
      final handle = vault.open(account);
      final first = VaultAccount.generate();
      await handle.replace(
        ProviderCredentials(
          'https://fixture.invalid',
          'person',
          'synthetic',
          library: first,
        ),
      );
      final guide = GuideAddress('https://guide.invalid/');
      final logins = <bool>[];
      var rejected = true;
      final accounts = XtreamAccounts(
        handle,
        (policy) => ScopedNetworkClient(
          FakeNetworkTransport((_, _) {
            logins.add(rejected);
            return NetworkResponse(
              200,
              NetworkHeaders({}),
              Stream.value(
                utf8.encode(
                  rejected
                      ? '{"user_info":{"auth":0}}'
                      : '{"user_info":{"auth":1,"status":"Active"}}',
                ),
              ),
            );
          }),
          policy,
          NetworkLimits(maxRetries: 0),
        ),
        now: () => now,
      );
      const movies = LibraryKind.movies;
      final favourite = LibraryKey(movies, '1');
      final movie = ProgressKey.movie('1');
      final lateArtwork = Completer<NetworkResponse>();
      final databases = <MemoryDatabase>[];
      int artwork = 0;
      final player = ScriptedPlayer();
      final diagnostics = MpvDiagnostics();
      late GuidecastSession session;
      GuidecastSession open() {
        final db = MemoryDatabase();
        databases.add(db);
        for (final kind in LibraryKind.values) {
          db.beginSection(kind)
            ..stage([
              GroupRow('a', 'Comedy'),
              ListingRow(
                '1',
                'Film',
                groups: ['a'],
                artwork: kind == movies ? '/poster.png' : null,
                format: 'mp4',
              ),
            ])
            ..commit(success: now);
        }
        db.beginGuide(GuideSource.provider)
          ..stage([
            GuideStation('a'),
            GuideInterval('a', now, now.add(const Duration(hours: 1)), 'News'),
          ])
          ..commit(now);
        if (databases.length == 1) {
          db.save(favourite, enabled: true);
          db.saveGuideSettings('1', const GuideSettings(channel: 15));
          db.progress.markWatched(movie, now);
        }
        return session = GuidecastSession(
          accounts.activePolicy,
          account: account,
          databasePath: 'unused',
          openDatabase: (_) => db,
          openVault: (account) => tv && databases.length == 2
              ? _InterruptedCleanup(vault.open(account), vault)
              : vault.open(account),
          createPlayer: (_) =>
              databases.length == 1 ? player : ScriptedPlayer(),
          diagnostics: databases.length == 1 ? diagnostics : null,
          connect: (policy) => ScopedNetworkClient(
            FakeNetworkTransport((request, _) {
              if (request.uri.path == '/poster.png') {
                artwork++;
                if (databases.length == 1) return lateArtwork.future;
              }
              throw NetworkFailure.offline;
            }),
            policy,
            NetworkLimits(maxRetries: 0),
          ),
        );
      }

      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: GuidecastRoot(
            signIn: SignIn(accounts),
            editor: EditAccount(accounts),
            onClose: handle.close,
            openSession: open,
            now: () => now,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final db = databases.single;
      await handle.replace(guide);

      Future<void> tap(String label) async {
        final f = find.byTooltip(label).evaluate().isNotEmpty
            ? find.byTooltip(label)
            : find.text(label).last;
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      Finder formField(Type type) => find.descendant(
        of: find.byType(GcPage).last,
        matching: find.byType(type),
      );
      Future<void> fill(String user) async {
        await tester.enterText(
          formField(GcTextField).first,
          'FIXTURE.invalid/',
        );
        await tester.enterText(formField(GcTextField).last, user);
        await tester.enterText(formField(GcPasswordField).first, 'updated');
        await tester.pump();
      }

      Future<void> capture(String stage) async {
        final folder = Platform.environment['GUIDECAST_EVIDENCE'];
        if (folder == null) return;
        final pending = captureImage(tester.element(find.byType(GcApp)));
        await tester.runAsync(() async {
          final image = await pending;
          final data = await image.toByteData();
          image.dispose();
          await File('$folder/$platform-account-$stage.rgba.gz')
              .writeAsBytes(gzip.encode(data!.buffer.asUint8List()));
        });
      }

      await tap('Movies');
      expect(artwork, greaterThan(0));
      await tap('Settings');
      await tap('Edit login');
      expect(
        tester
            .widget<GcTextField>(formField(GcTextField).first)
            .focusNode!
            .hasFocus,
        isTrue,
      );
      await capture('edit');
      await fill('other');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Account change cancelled'), findsOneWidget);
      expect(find.text('other'), findsNothing);
      await tap('Close');
      await tap('Edit login');
      await fill('other');
      await tap('Verify and save');
      expect(find.textContaining('AC103'), findsOneWidget);
      expect(databases, hasLength(1));
      expect(db.isSaved(favourite), isTrue);
      rejected = false;
      await tap('Verify and save');
      expect(find.text('Replace this account?'), findsOneWidget);
      await tester.sendKeyEvent(
        tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
      );
      await tester.pumpAndSettle();
      expect(find.text('Replace this account?'), findsNothing);
      expect(
        (await handle.read(VaultKey.login)).library!.id == first.id,
        isTrue,
      );
      await fill('person');
      await tap('Verify and save');
      expect(find.textContaining('Login updated.'), findsOneWidget);
      expect(logins, [true, false, false]);
      expect(accounts.library!.id == first.id, isTrue);
      expect((await handle.read(VaultKey.login)).password == 'updated', isTrue);
      expect(await handle.read(VaultKey.guide), same(guide));
      expect(db.isSaved(favourite), isTrue);
      expect(db.progress.read(movie), isNotNull);
      expect(db.guideSettings('1')?.channel, 15);
      await tap('Done');
      await tap('Edit login');
      await fill('other');
      await tap('Verify and save');
      session.playback.tune(LiveChannel('1', label: 'Film'));
      await tester.pumpAndSettle();
      expect(player.commands, contains('open'));
      final delayedFrame = diagnostics.onFirstFrame!;
      final staged = db.beginSection(movies)..stage([ListingRow('2', 'Old')]);
      final writer = db.progress.begin(movie);
      await tap('Erase and replace');
      expect(databases, hasLength(2));
      expect(accounts.library!.id == first.id, isFalse);
      await expectLater(
        handle.read(VaultKey.guide),
        throwsA(VaultFailure.missing),
      );

      expect(player.commands.last, 'stop');
      expect(diagnostics.onFirstFrame, isNull);
      delayedFrame(1);
      player.publish(const PositionChanged(1, Duration(minutes: 2)));
      lateArtwork.complete(
        NetworkResponse(200, NetworkHeaders({}), Stream.value([1, 2, 3])),
      );
      await tester.pumpAndSettle();
      expect(
        () => staged.commit(success: now),
        throwsA(isA<DatabaseFailure>()),
      );
      expect(writer.save(WatchProgress.watched(now)), isFalse);
      final clean = databases.last;
      expect(clean.count(movies), 1);
      expect(clean.channelVideos({'1'}), isEmpty);
      expect(clean.progress.read(movie), isNull);
      expect(clean.isSaved(favourite), isFalse);
      expect(clean.guideSettings('1')?.channel ?? 0, 0);
      final before = artwork;
      await tap('Movies');
      expect(artwork, greaterThan(before));
      await tap('Settings');
      await tap('Sign out');
      await tap('Continue');
      expect(find.textContaining('permanently erases'), findsOneWidget);
      final focus = FocusManager.instance.primaryFocus!.context!;
      expect(
        find.descendant(
          of: find.byWidget(focus.widget),
          matching: find.text('Keep current account'),
        ),
        findsOneWidget,
      );
      await capture('confirm');
      if (!tv) {
        vault.failure = VaultFailure.denied;
        await tap('Erase and sign out');
        expect(find.textContaining('AC301'), findsOneWidget);
        expect(clean.count(movies), 1);
        expect(clean.resetPending, isFalse);
        vault.failure = null;
        await tap('Continue');
      }
      await tap('Erase and sign out');
      if (tv) {
        expect(find.textContaining('AC446'), findsOneWidget);
        expect(clean.resetPending, isTrue);
        expect(clean.count(movies), isNull);
        await tap('Retry reset');
      }
      expect(find.text('Sign in to Guidecast'), findsOneWidget);
      expect(await accounts.restore(), isFalse);
      expect(logins, hasLength(4));
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
    });
  }
}
