import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, MethodCall, MethodChannel, PlatformException;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/android_storage.dart';
import 'package:guidecast/main_android.dart';
import 'package:vault_core/vault_core.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('guidecast.android/storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const marker = 'injected-private-marker';
  PlatformException failure(String code) =>
      PlatformException(code: code, message: marker, details: marker);

  void handle(Future<Object?> Function(MethodCall) callback) {
    messenger.setMockMethodCallHandler(channel, callback);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  Directory privateHome() {
    final parent = Directory.systemTemp.createTempSync('tv_test_');
    addTearDown(() => parent.deleteSync(recursive: true));
    return Directory('${parent.path}/no_backup/guidecast')
      ..createSync(recursive: true);
  }

  test(
    'the host channel preserves a scoped login and strips native errors',
    () async {
      final account = VaultAccount.generate();
      Uint8List? record;
      String? reason;
      handle((call) async {
        if (reason != null) throw failure(reason);
        final request = call.arguments as Map<Object?, Object?>;
        expect(request['account'] == account.id, isTrue);
        expect(request['slot'], 'login');
        if (call.method == 'replace') {
          record = request['record'] as Uint8List;
          return Uint8List(0);
        }
        return record;
      });
      final vault = openAndroidVault(account);
      addTearDown(vault.close);
      final library = VaultAccount.generate();
      await vault.replace(
        ProviderCredentials(
          'https://example.invalid',
          'viewer',
          marker,
          library: library,
        ),
      );
      final login = await vault.read(VaultKey.login);
      expect(
        login.library?.id == library.id && login.password == marker,
        isTrue,
      );
      for (final entry in {
        'missing': VaultFailure.missing,
        'denied': VaultFailure.denied,
        'inaccessible': VaultFailure.inaccessible,
        'invalid': VaultFailure.invalid,
        'cleanupRequired': VaultFailure.cleanupRequired,
        'failed': VaultFailure.failed,
        marker: VaultFailure.failed,
      }.entries) {
        reason = entry.key;
        await expectLater(vault.read(VaultKey.login), throwsA(entry.value));
      }
      reason = 'missing';
      await expectLater(vault.replace(login), throwsA(VaultFailure.failed));
      reason = 'denied';
      await expectLater(vault.clear(), throwsA(VaultFailure.cleanupRequired));
      reason = null;
      await expectLater(
        vault.read(VaultKey.login),
        throwsA(VaultFailure.cleanupRequired),
      );
    },
  );

  test('a running read cannot leak a credential after close', () async {
    final started = Completer<void>();
    final reply = Completer<Uint8List>();
    handle((_) {
      started.complete();
      return reply.future;
    });
    final vault = openAndroidVault(VaultAccount.generate());
    final pending = vault.read(VaultKey.guide);
    await started.future;
    vault.close();
    reply.complete(
      Uint8List.fromList('["https://example.invalid/$marker"]'.codeUnits),
    );
    await expectLater(pending, throwsA(VaultFailure.closed));
  });

  for (final entry in {
    'denied': ('TV101', 'Unlock this TV profile'),
    'outside': ('TV102', 'Restart your TV'),
    'corrupt': ('TV103', 'request help'),
    'file': ('TV104', 'Check available TV storage'),
    marker: ('TV105', 'Reopen the app'),
  }.entries) {
    testWidgets('startup recovers safely with ${entry.value.$1}', (
      tester,
    ) async {
      final home = privateHome();
      final id = '${home.path}/account.id';
      if (entry.key == 'corrupt') File(id).writeAsStringSync(marker);
      if (entry.key == 'file') Directory(id).createSync();
      handle(
        (_) async => switch (entry.key) {
          'outside' => home.parent.path,
          'file' || 'corrupt' => home.path,
          _ => throw failure(entry.key),
        },
      );
      await tester.pumpWidget(await androidTvApp());
      await tester.pumpAndSettle();
      expect(find.textContaining(entry.value.$1), findsOneWidget);
      expect(find.textContaining(entry.value.$2), findsOneWidget);
      expect(find.textContaining(marker), findsNothing);
      expect(find.byType(GcPasswordField), findsNothing);
    });
  }

  testWidgets('TV setup uses system text input, Down, Select and native Back', (
    tester,
  ) async {
    final home = privateHome();
    var writes = 0;
    handle((call) async {
      if (call.method == 'directory') return home.path;
      if (call.method == 'read') throw failure('missing');
      writes++;
      return Uint8List(0);
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(await androidTvApp());
    // Earlier non-widget calls may own the serialized transport's last Future.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(
      find.text('Sign in to Guidecast'),
      findsOneWidget,
      reason: find.text('Opening your account…').evaluate().isEmpty
          ? 'Unexpected recovery page'
          : 'Pending account restore',
    );
    for (final (step, value) in [
      'http://example.invalid',
      'viewer',
      marker,
    ].indexed) {
      final focus = step < 2
          ? tester
                .widget<GcTextField>(find.byType(GcTextField).at(step))
                .focusNode!
          : tester
                .widget<GcPasswordField>(find.byType(GcPasswordField))
                .focusNode!;
      expect(focus.hasFocus, isTrue, reason: 'Field $step focus');
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(
        tester.testTextInput.hasAnyClients,
        isTrue,
        reason: 'Field $step input',
      );
      tester.testTextInput.enterText(value);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Use an insecure connection?'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Sign in to Guidecast'), findsOneWidget);
    expect(find.text('Use an insecure connection?'), findsNothing);
    expect(writes, 0);
  });
}
