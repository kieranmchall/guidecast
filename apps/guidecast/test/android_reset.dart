import 'dart:convert';
import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/account.dart';
import 'package:guidecast/main.dart' show GuidecastRoot;
import 'package:guidecast/main_android.dart';
import 'package:vault_core/vault_core.dart';

/// Interrupt the first erase before dispatch, leaving real records to delete
/// on retry. All other operations use the supplied vault on both platforms.
final class _InterruptedVault implements CredentialVault {
  _InterruptedVault(this.vault);
  final CredentialVault vault;
  bool interrupted = false;

  @override
  Future<void> clear() async {
    if (!interrupted) {
      interrupted = true;
      throw VaultFailure.cleanupRequired;
    }
    await vault.clear();
  }

  @override
  Future<T> read<T extends VaultSecret>(VaultKey<T> key) => vault.read(key);
  @override
  Future<void> replace(VaultSecret candidate) => vault.replace(candidate);
  @override
  Future<void> delete(VaultKey<VaultSecret> key) => vault.delete(key);
  @override
  void close() => vault.close();
}

void androidResetContract(
  Future<Directory> Function() applicationDirectory,
  CredentialVault Function(VaultAccount) openVault,
) {
  testWidgets('pending TV reset blocks access until Select retries deletion', (
    tester,
  ) async {
    final parent = (await tester.runAsync(applicationDirectory))!;
    final home = parent.createTempSync('reset_');
    addTearDown(() => home.deleteSync(recursive: true));
    final seed = AccountHost(home, openVault: openVault);
    final vault = openVault(seed.account);
    seed.close();
    // Drain the serial adapter in the same widget clock that opened it.
    try {
      await _exerciseReset(tester, home, vault, openVault);
    } finally {
      try {
        await vault.clear();
      } finally {
        vault.close();
      }
    }
  });
}

Future<void> _exerciseReset(
  WidgetTester tester,
  Directory home,
  CredentialVault vault,
  CredentialVault Function(VaultAccount) openVault,
) async {
  final library = VaultAccount.generate();
  await vault.replace(
    ProviderCredentials(
      'http://127.0.0.1',
      'test-viewer',
      'test-only',
      library: library,
    ),
  );
  await vault.replace(GuideAddress('https://example.invalid/synthetic'));
  await vault.replace(
    PinVerifier(
      base64Encode(List.filled(16, 1)),
      base64Encode(List.filled(32, 2)),
      600000,
    ),
  );

  final path = '${home.path}/${library.id}.sqlite';
  const movies = LibraryKind.movies;
  final key = ProgressKey.movie('1');
  final group = LibraryKey(movies, 'private');
  void publish(LocalDatabase db) {
    db.beginSection(movies)
      ..stage([
        GroupRow(group.id, 'Protected'),
        ListingRow('1', 'Synthetic movie', groups: [group.id]),
      ])
      ..commit();
  }

  final original = openLocalDatabase(path);
  try {
    publish(original);
    original.save(key.listing, enabled: true);
    expect(original.progress.markWatched(key, DateTime.utc(2026)), isTrue);
    original.changeGroup(group, GroupChange.hide);
    original.setProtected(group, enabled: true);
    original.recordAttempts((failures: 1, retryAfter: null));
    // Simulate loss of the process just after reset confirmation.
    original.markResetPending();
  } finally {
    original.close();
  }

  await tester.pumpWidget(
    await androidTvApp(
      applicationDirectory: () async => home,
      openVault: (account) => _InterruptedVault(openVault(account)),
    ),
  );
  Future<void> waitFor(String text) async {
    // Native Keystore replies may arrive between frames on a device.
    for (var i = 0; i < 200; i++) {
      await tester.pump();
      expect(find.text('Explore'), findsNothing);
      expect(find.text('Synthetic movie'), findsNothing);
      if (find.text(text).evaluate().isNotEmpty) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }
    fail('TV reset never reached $text');
  }

  await waitFor('Retry reset');
  expect(find.textContaining('AC446'), findsOneWidget);
  expect(find.byType(GcPasswordField), findsNothing);
  final blocked = openLocalDatabase(path);
  try {
    expect(blocked.resetPending, isTrue);
    expect(blocked.count(movies), isNull);
    expect(
      (await vault.read(VaultKey.login)).library?.id == library.id,
      isTrue,
    );
  } finally {
    blocked.close();
  }

  await tester.sendKeyEvent(LogicalKeyboardKey.select);
  await waitFor('Sign in to Guidecast');
  await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
  for (final key in [VaultKey.login, VaultKey.guide, VaultKey.verifier]) {
    await expectLater(vault.read(key), throwsA(VaultFailure.missing));
  }
  final reopened = await androidTvApp(
    applicationDirectory: () async => home,
    openVault: openVault,
  );
  final fresh = reopened.home as GuidecastRoot;
  addTearDown(fresh.onClose);
  expect(await fresh.signIn.restore(), isA<NeedsSetup>());
  final erased = openLocalDatabase(path);
  addTearDown(erased.close);
  expect(erased.resetPending, isFalse);
  expect(erased.count(movies), isNull);
  expect(erased.hasProtection, isFalse);
  expect(erased.pinAttempts.failures, 0);
  // Republish identical IDs so dormant preferences cannot hide an incomplete erase.
  publish(erased);
  expect(erased.groups(LibraryPage(movies)).single.hidden, isFalse);
  expect(erased.groupAccess(group), GroupAccess.normal);
  expect(erased.isSaved(key.listing), isFalse);
  expect(erased.progress.read(key), isNull);
}
