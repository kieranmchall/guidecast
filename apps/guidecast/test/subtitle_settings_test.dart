import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:account_application/account_application.dart';
import 'package:account_data/account_data.dart';
import 'package:account_data/subtitles.dart';
import 'package:account_domain/subtitles.dart';
import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

/// A corrupt record remains unreadable across checks. Only a successful
/// replacement or deletion of that particular record repairs the slot.
final class _DamagedSlot implements CredentialVault {
  _DamagedSlot(this.store, this.corrupt);
  final CredentialVault store;
  final OpenSubtitlesSession corrupt;

  @override
  Future<T> read<T extends VaultSecret>(VaultKey<T> key) async {
    final result = await store.read(key);
    if (identical(result, corrupt)) throw VaultFailure.invalid;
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

final class _Fixture implements SubtitleAuthenticator {
  _Fixture(this.now);
  final DateTime Function() now;
  bool rejected = false;
  int calls = 0;
  bool cancelled = false;
  Completer<OpenSubtitlesSession>? pending;
  @override
  void cancel() => cancelled = true;

  @override
  Future<OpenSubtitlesSession> authenticate(SubtitleLogin login) async {
    calls++;
    if (login.username != 'subtitle-viewer' ||
        login.password != 'subtitle-input') {
      throw StateError('unexpected audience');
    }
    if (pending case final result?) return result.future;
    if (rejected) throw SubtitleCause.rejected;
    return OpenSubtitlesSession(
      'synthetic-grant',
      now().add(const Duration(minutes: 1)),
    );
  }
}

Future<ByteData> _font(String name) async {
  final file = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
  );
  return ByteData.sublistView(await file.readAsBytes());
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await (FontLoader('Roboto')
          ..addFont(_font('Roboto-Regular.ttf'))
          ..addFont(_font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(_font('MaterialIcons-Regular.otf'))).load();
  });

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    for (final configured in [true, false]) {
      testWidgets(
        '$platform independent subtitle session, configured=$configured',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = tv
              ? const Size(1280, 720)
              : const Size(1024, 768);
          addTearDown(tester.view.reset);
          var now = DateTime.utc(2030);
          final auth = _Fixture(() => now);
          final store = FakeVaultStore();
          final account = VaultAccount.generate();
          final handle = store.open(account);
          final corrupt = OpenSubtitlesSession(
            'synthetic-corrupt',
            DateTime.utc(2031),
          );
          final db = MemoryDatabase();
          final network = FakeNetworkTransport(
            (_, _) => throw NetworkFailure.offline,
          );
          final provider = ProviderCredentials(
            'https://fixture.invalid',
            'provider-viewer',
            'provider-input',
          );
          await handle.replace(provider);
          for (final kind in LibraryKind.values) {
            db.beginSection(kind).commit(success: now);
          }
          db.beginGuide(GuideSource.provider)
            ..stage([
              GuideStation('a'),
              GuideInterval(
                'a',
                now,
                now.add(const Duration(hours: 1)),
                'Synthetic programme',
              ),
            ])
            ..commit(now);
          var reset = false;
          await tester.pumpWidget(
            GcApp(
              tv: tv,
              home: SignedInLibrary(
                now: () => now,
                editor: EditAccount(
                  XtreamAccounts(
                    handle,
                    (_) => throw NetworkFailure.offline,
                    now: () => now,
                  ),
                ),
                onReset: () => reset = true,
                openSession: () => GuidecastSession(
                  OriginPolicy(),
                  account: account,
                  databasePath: 'unused',
                  openDatabase: (_) => db,
                  openVault: (id) => _DamagedSlot(store.open(id), corrupt),
                  subtitleAuthenticator: configured ? auth : null,
                  createPlayer: (_) => ScriptedPlayer(),
                  connect: (policy) =>
                      ScopedNetworkClient(network, policy, NetworkLimits()),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          Future<void> tap(String label) async {
            final finder = find.byTooltip(label).evaluate().isNotEmpty
                ? find.byTooltip(label).first
                : find.text(label).last;
            await tester.ensureVisible(finder);
            await tester.pumpAndSettle();
            await tester.tap(finder);
            await tester.pumpAndSettle();
          }

          Future<void> capture(String stage) async {
            final folder = Platform.environment['GUIDECAST_EVIDENCE'];
            if (folder == null) return;
            final pending = captureImage(tester.element(find.byType(GcApp)));
            await tester.runAsync(() async {
              final image = await pending;
              final data = await image.toByteData();
              image.dispose();
              await File('$folder/$platform-subtitles-$stage.rgba.gz')
                  .writeAsBytes(gzip.encode(data!.buffer.asUint8List()));
            });
          }

          final primary = tv
              ? LogicalKeyboardKey.select
              : LogicalKeyboardKey.enter;
          Future<void> enter() async {
            await tester.sendKeyEvent(primary);
            await tester.pumpAndSettle();
          }

          Finder fields(Type type) => find.descendant(
            of: find.byType(GcPage).last,
            matching: find.byType(type),
          );
          Future<void> fill() async {
            await tester.enterText(
              fields(GcTextField).first,
              'subtitle-viewer',
            );
            await tester.enterText(
              fields(GcPasswordField).first,
              'subtitle-input',
            );
            await tester.pump();
          }

          void redacted() {
            for (final marker in [
              'provider-viewer',
              'provider-input',
              'subtitle-input',
              'subtitle-viewer',
              'synthetic-grant',
              'synthetic-corrupt',
              'synthetic-expired-candidate',
            ]) {
              expect(find.textContaining(marker), findsNothing);
              expect(find.bySemanticsLabel(RegExp(marker)), findsNothing);
            }
          }

          await tap('Settings');
          await tap('OpenSubtitles account');
          expect(find.text('Not connected.'), findsOneWidget);
          redacted();
          if (!configured) {
            expect(find.textContaining('OS301'), findsOneWidget);
            expect(find.text('Connect OpenSubtitles'), findsNothing);
            expect(fields(GcTextField), findsNothing);
            expect(fields(GcPasswordField), findsNothing);
            await capture('unavailable');
            await handle.replace(
              OpenSubtitlesSession('synthetic-grant', DateTime.utc(2031)),
            );
            await tap('Check status');
            expect(find.text('Disconnect'), findsOneWidget);
            await tap('Disconnect');
            await tap('Remove session');
            await expectLater(
              handle.read(VaultKey.openSubtitles),
              throwsA(VaultFailure.missing),
            );
            expect(auth.calls, 0);
            await tap('Close');
          } else {
            final connectButton = tester
                .widget<GcButton>(
                  find.widgetWithText(GcButton, 'Connect OpenSubtitles'),
                )
                .focusNode!;
            expect(connectButton.hasFocus, isTrue);
            await enter();
            expect(
              tester.widget<GcTextField>(fields(GcTextField).first).focusNode,
              isNot(same(connectButton)),
            );
            expect(
              tester
                  .widget<GcTextField>(fields(GcTextField).first)
                  .focusNode!
                  .hasFocus,
              isTrue,
            );
            await capture('form');
            final next = tv
                ? LogicalKeyboardKey.arrowDown
                : LogicalKeyboardKey.tab;
            for (var field = 0; field < 3; field++) {
              await tester.sendKeyEvent(next);
              await tester.pumpAndSettle();
            }
            final focused = FocusManager.instance.primaryFocus!.context!;
            expect(
              find.descendant(
                of: find.byWidget(focused.widget),
                matching: find.text('Connect'),
              ),
              findsOneWidget,
            );
            await fill();
            final verifier = PinVerifier(
              base64Encode(List.filled(16, 1)),
              base64Encode(List.filled(32, 2)),
              600000,
            );
            await handle.replace(verifier);
            await tap('Connect');
            expect(find.textContaining('AC201'), findsOneWidget);
            expect(auth.calls, 0);
            redacted();
            await handle.delete(VaultKey.verifier);
            auth.rejected = true;
            await fill();
            await tap('Connect');
            expect(find.textContaining('OS305'), findsOneWidget);
            expect(auth.calls, 1);
            redacted();
            await capture('rejected');
            auth.rejected = false;
            await fill();
            final ack = Completer<void>();
            store.afterMutation = () {
              store.afterMutation = null;
              return ack.future;
            };
            await tester.tap(find.text('Connect'));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 100));
            expect(find.text('Saving changes…'), findsOneWidget);
            redacted();
            if (tv) {
              await tester.binding.handlePopRoute();
            } else {
              await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            }
            await tester.pump();
            expect(find.text('Saving changes…'), findsOneWidget);
            ack.complete();
            await tester.pumpAndSettle();
            expect(find.text('Session saved on this device.'), findsOneWidget);
            redacted();
            await capture('saved');
            final check = find.widgetWithText(GcButton, 'Check status');
            final initial = tester.widget<GcButton>(check).focusNode!;
            expect(initial.hasFocus, isTrue);
            await enter();
            final refreshed = tester.widget<GcButton>(check).focusNode!;
            expect(refreshed, isNot(same(initial)));
            expect(refreshed.hasFocus, isTrue);
            await capture('rechecked');
            store.failure = VaultFailure.denied;
            await tap('Check status');
            expect(find.textContaining('OS122'), findsOneWidget);
            expect(
              find.textContaining('Allow secure storage access'),
              findsOneWidget,
            );
            expect(find.text('Connect OpenSubtitles'), findsNothing);
            expect(find.text('Disconnect'), findsNothing);
            redacted();
            store.failure = null;
            await tap('Check status');
            expect(find.text('Session saved on this device.'), findsOneWidget);
            now = now.add(const Duration(minutes: 1));
            await tester.pump(const Duration(minutes: 1));
            await tester.pumpAndSettle();
            final savedExpiry = find.text(
              'The saved sign-in has expired. (OS108)',
            );
            expect(savedExpiry.hitTestable(), findsOneWidget);
            expect(find.text('Session saved on this device.'), findsNothing);
            redacted();
            await capture('saved-expired');

            // A new grant can expire before it reaches secure storage.
            final previous = await handle.read(VaultKey.openSubtitles);
            await enter();
            auth.pending = Completer<OpenSubtitlesSession>()
              ..complete(
                OpenSubtitlesSession('synthetic-expired-candidate', now),
              );
            await fill();
            await tap('Connect');
            auth.pending = null;
            expect(
              find
                  .text(
                    'The new session expired before it could be saved. Sign in again. (OS308)',
                  )
                  .hitTestable(),
              findsOneWidget,
            );
            expect(savedExpiry, findsNothing);
            expect(await handle.read(VaultKey.openSubtitles), same(previous));
            expect(
              tester
                  .widget<GcTextField>(fields(GcTextField).first)
                  .focusNode!
                  .hasFocus,
              isTrue,
            );
            redacted();
            await capture('login-expired');
            await fill();
            await tap('Connect');
            expect(find.textContaining('OS308'), findsNothing);
            expect(find.text('Session saved on this device.'), findsOneWidget);
            expect(
              (await handle.read(VaultKey.openSubtitles)).isValidAt(now),
              isTrue,
            );
            redacted();

            now = now.add(const Duration(minutes: 1));
            await tester.pump(const Duration(minutes: 1));
            await tester.pumpAndSettle();
            expect(savedExpiry, findsOneWidget);
            await tap('Disconnect');
            await tap('Cancel');
            expect(savedExpiry, findsOneWidget);
            await tap('Disconnect');
            await handle.replace(verifier);
            await tap('Remove session');
            expect(find.textContaining('AC201'), findsOneWidget);
            expect(
              (await handle.read(VaultKey.openSubtitles)).isValidAt(now),
              isFalse,
            );
            await handle.delete(VaultKey.verifier);
            await tap('Remove session');
            expect(find.text('Not connected.'), findsOneWidget);
            await expectLater(
              handle.read(VaultKey.openSubtitles),
              throwsA(VaultFailure.missing),
            );

            await tap('Connect OpenSubtitles');
            await fill();
            final pending = auth.pending = Completer<OpenSubtitlesSession>();
            await tester.tap(find.text('Connect'));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 100));
            expect(find.text('Checking sign-in…'), findsOneWidget);
            redacted();
            if (tv) {
              for (final state in [
                AppLifecycleState.inactive,
                AppLifecycleState.hidden,
                AppLifecycleState.inactive,
                AppLifecycleState.resumed,
              ]) {
                tester.binding.handleAppLifecycleStateChanged(state);
                await tester.pumpAndSettle();
              }
              expect(find.textContaining('For your privacy'), findsOneWidget);
              await tap('Close');
            } else {
              await tester.sendKeyEvent(LogicalKeyboardKey.escape);
              await tester.pumpAndSettle();
            }
            expect(auth.cancelled, isTrue);
            pending.complete(
              OpenSubtitlesSession('synthetic-grant', DateTime.utc(2031)),
            );
            await tester.pumpAndSettle();
            await expectLater(
              handle.read(VaultKey.openSubtitles),
              throwsA(VaultFailure.missing),
            );
            redacted();
          }
          await handle.replace(corrupt);
          await tap('OpenSubtitles account');
          final action = configured ? 'Connect OpenSubtitles' : 'Disconnect';
          void recovery() {
            expect(
              find.textContaining('Invalid saved sign-in.').hitTestable(),
              findsOneWidget,
            );
            expect(
              find.textContaining('(OS124)').hitTestable(),
              findsOneWidget,
            );
            expect(find.text('Disconnect'), findsOneWidget);
            expect(
              find.text('Connect OpenSubtitles'),
              configured ? findsOneWidget : findsNothing,
            );
            final button = tester.widget<GcButton>(
              find.widgetWithText(GcButton, action),
            );
            expect(button.focusNode!.hasFocus, isTrue);
            redacted();
          }

          recovery();
          await tap('Check status');
          recovery();
          final mode = configured ? 'replace' : 'remove';
          await capture('corrupt-$mode');
          for (final (failure, code) in [
            (VaultFailure.denied, 'OS122'),
            (VaultFailure.inaccessible, 'OS121'),
          ]) {
            store.failure = failure;
            await tap('Check status');
            expect(find.textContaining(code), findsOneWidget);
            expect(find.text('Connect OpenSubtitles'), findsNothing);
            expect(find.text('Disconnect'), findsNothing);
          }
          store.failure = null;
          await tap('Check status');
          recovery();
          await enter();
          await tap('Cancel');
          recovery();
          await enter();
          final before = auth.calls;
          auth.pending = null;
          await handle.replace(
            PinVerifier(
              base64Encode(List.filled(16, 1)),
              base64Encode(List.filled(32, 2)),
              600000,
            ),
          );
          if (configured) await fill();
          final confirm = configured ? 'Connect' : 'Remove session';
          await tap(confirm);
          expect(find.textContaining('AC201'), findsOneWidget);
          expect(auth.calls, before);
          expect(await handle.read(VaultKey.openSubtitles), same(corrupt));
          redacted();
          await capture('blocked-$mode');
          await handle.delete(VaultKey.verifier);
          if (configured) await fill();
          await tap(confirm);
          await tap('Check status');
          if (configured) {
            expect(find.text('Session saved on this device.'), findsOneWidget);
            expect(auth.calls, before + 1);
            expect(
              await handle.read(VaultKey.openSubtitles),
              isNot(same(corrupt)),
            );
          } else {
            expect(find.text('Not connected.'), findsOneWidget);
            expect(auth.calls, before);
            await expectLater(
              handle.read(VaultKey.openSubtitles),
              throwsA(VaultFailure.missing),
            );
          }
          redacted();
          await capture('repaired-$mode');
          await tap('Close');
          expect(await handle.read(VaultKey.login), same(provider));
          expect(network.requests, 0);
          await handle.replace(
            OpenSubtitlesSession('synthetic-grant', DateTime.utc(2031)),
          );
          await tap('Forgot PIN');
          expect(find.textContaining('subtitle session'), findsOneWidget);
          await tester.tap(find.text('Erase all data'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(reset, isTrue);
          await expectLater(
            handle.read(VaultKey.openSubtitles),
            throwsA(VaultFailure.missing),
          );
          await expectLater(
            handle.read(VaultKey.login),
            throwsA(VaultFailure.missing),
          );
          expect(network.requests, 0);
          await tester.pumpWidget(
            const GcApp(home: GcStatus(message: 'Closed')),
          );
          await tester.pump();
          handle.close();
        },
      );
    }
  }
}
