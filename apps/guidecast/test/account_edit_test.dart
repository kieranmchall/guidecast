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

final class _TestVault implements CredentialVault {
  _TestVault(this.vault, this.store);
  final CredentialVault vault;
  final FakeVaultStore store;
  bool first = true;
  Completer<void>? pending;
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
  Future<void> replace(VaultSecret candidate) async {
    if (pending case final operation?) {
      await operation.future;
      throw VaultFailure.denied;
    }
    await vault.replace(candidate);
  }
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
      final handle = _TestVault(vault.open(account), vault);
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
      final replacementArtwork = Completer<NetworkResponse>();
      var replacementRequests = 0;
      var delayed = false;
      // Synthetic blue PNG reused from the guide logo fixture.
      final poster = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAABgAAAAwCAYAAAALiLqjAAAAOklEQVR4nO3NMREAMAgAMbxUSf1LQUQrgYGF4zL8+olzM4pep2oOAAAAgDFAawAAAAAAAAAAAADWAB8mXuAIS3ZmPgAAAABJRU5ErkJggg==',
      );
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
              if (kind == movies && databases.length == 1)
                ListingRow(
                  '2',
                  'Animation',
                  groups: ['a'],
                  artwork: '/delayed.png',
                  format: 'mp4',
                ),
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
              ? _TestVault(vault.open(account), vault)
              : vault.open(account),
          createPlayer: (_) =>
              databases.length == 1 ? player : ScriptedPlayer(),
          diagnostics: databases.length == 1 ? diagnostics : null,
          connect: (policy) => ScopedNetworkClient(
            FakeNetworkTransport((request, _) {
              if (request.uri.path == '/poster.png') {
                if (!identical(db, databases.first)) {
                  replacementRequests++;
                  return replacementArtwork.future;
                }
                artwork++;
                return NetworkResponse(
                  200,
                  NetworkHeaders({}),
                  Stream.value(poster),
                );
              }
              if (request.uri.path == '/delayed.png') {
                delayed = true;
                return lateArtwork.future;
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

      Future<void> waitForDecode() async {
        for (var i = 0; i < 100 && GcArtwork.retained.bytes == 0; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pumpAndSettle();
        }
        expect(GcArtwork.retained.bytes, greaterThan(0));
      }

      Future<void> hideAndResume() async {
        for (final transition in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(transition);
          await tester.pumpAndSettle();
        }
      }

      await tap('Movies');
      expect(artwork, greaterThan(0));
      expect(delayed, isTrue);
      await waitForDecode();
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
      await tester.enterText(
        formField(GcTextField).first,
        'http://fixture.invalid',
      );
      await tap('Verify and save');
      expect(find.text('Allow HTTP'), findsOneWidget);
      await hideAndResume();
      expect(find.text('Allow HTTP'), findsNothing);
      expect(find.textContaining('fixture.invalid'), findsNothing);
      expect(logins, isEmpty);
      expect(find.text('Account change cancelled'), findsOneWidget);
      expect(find.text('other'), findsNothing);
      await tap('Close');
      await tap('Sign out');
      await tap('Continue');
      expect(find.text('Erase and sign out'), findsOneWidget);
      await hideAndResume();
      expect(find.text('Erase and sign out'), findsNothing);
      expect(find.text('Account change cancelled'), findsOneWidget);
      expect(db.resetPending, isFalse);
      await tap('Close');
      await tap('Edit login');
      await fill('other');
      vault.failure = VaultFailure.denied;
      await tap('Verify and save');
      expect(find.textContaining('AC2101'), findsOneWidget);
      expect(
        find.textContaining('Allow secure storage access'),
        findsOneWidget,
      );
      vault.failure = VaultFailure.invalid;
      await tap('Verify and save');
      expect(find.textContaining('AC2104'), findsOneWidget);
      expect(find.textContaining('Cannot read the saved PIN'), findsOneWidget);
      vault.failure = null;
      expect(logins, isEmpty);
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
      handle.pending = Completer<void>();
      await tap('Verify and save');
      expect(find.text('Saving changes…'), findsOneWidget);
      await hideAndResume();
      handle.pending!.complete();
      await tester.pumpAndSettle();
      handle.pending = null;
      expect(find.textContaining('AC303'), findsOneWidget);
      expect(find.text('person'), findsNothing);
      expect(find.text('Verify and save'), findsNothing);
      expect(
        (await handle.read(VaultKey.login)).password == 'synthetic',
        isTrue,
      );
      await tap('Close');
      await tap('Edit login');
      await fill('person');
      handle.pending = Completer<void>();
      await tap('Verify and save');
      handle.pending!.complete();
      await tester.pumpAndSettle();
      handle.pending = null;
      expect(find.textContaining('AC303'), findsOneWidget);
      await tap('Verify and save');
      expect(find.textContaining('AC101'), findsOneWidget);
      await fill('person');
      // A synchronous vault denial may arrive before the saving page
      // paints. The old text controllers must still be retired.
      handle.pending = Completer<void>()..complete();
      await tap('Verify and save');
      handle.pending = null;
      expect(find.textContaining('AC303'), findsOneWidget);
      expect(find.text('person').evaluate().isEmpty, isTrue);
      await fill('person');
      await tap('Verify and save');
      expect(find.textContaining('Login updated.'), findsOneWidget);
      expect(logins, [true, false, false, false, false, false]);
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
      expect(GcArtwork.retained.bytes, greaterThan(0));
      await tap('Erase and replace');
      expect(GcArtwork.retained, (entries: 0, bytes: 0, live: 0, pending: 0));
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
        NetworkResponse(200, NetworkHeaders({}), Stream.value(poster)),
      );
      await tester.pumpAndSettle();
      expect(
        () => staged.commit(success: now),
        throwsA(isA<DatabaseFailure>()),
      );
      expect(GcArtwork.retained, (entries: 0, bytes: 0, live: 0, pending: 0));
      expect(writer.save(WatchProgress.watched(now)), isFalse);
      final clean = databases.last;
      expect(clean.count(movies), 1);
      expect(clean.channelVideos({'1'}), isEmpty);
      expect(clean.progress.read(movie), isNull);
      expect(clean.isSaved(favourite), isFalse);
      expect(clean.guideSettings('1')?.channel ?? 0, 0);
      // Home now displays the replacement account’s own poster. Keep it
      // pending until the old image and late completion are both excluded.
      expect(replacementRequests, 1);
      // Use a different image while keeping the same title, ID and path.
      final replacement = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAADAAAAAYCAYAAAC8/X7cAAAAQUlEQVR4nO3PIQEAIADAMGoQgv6hCAEhEBdM3H9jrzkeO2Wv8wAAAAAA7QBAPQBQDwDUAwD1AEA9AFAPANQD3wMuBvdZCHoAwlIAAAAASUVORK5CYII=',
      );
      replacementArtwork.complete(
        NetworkResponse(200, NetworkHeaders({}), Stream.value(replacement)),
      );
      await tester.pumpAndSettle();
      await waitForDecode();
      await tap('Movies');
      expect(replacementRequests, 1);
      await waitForDecode();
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
      expect(GcArtwork.retained.bytes, greaterThan(0));
      await tap('Erase and sign out');
      expect(GcArtwork.retained, (entries: 0, bytes: 0, live: 0, pending: 0));
      if (tv) {
        expect(find.textContaining('AC446'), findsOneWidget);
        expect(clean.resetPending, isTrue);
        expect(clean.count(movies), isNull);
        await tap('Retry reset');
      }
      expect(find.text('Sign in to Guidecast'), findsOneWidget);
      expect(await accounts.restore(), isFalse);
      expect(logins, hasLength(7));
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
    });
  }
}
