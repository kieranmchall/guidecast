import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:account_application/subtitles.dart';
import 'package:account_data/subtitles.dart';
import 'package:account_domain/account_domain.dart';
import 'package:account_domain/subtitles.dart';
import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/account.dart';
import 'package:guidecast/main.dart';
import 'package:navigation_presentation/navigation_presentation.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'home_fixture.dart' show loadHomeFonts;

final class _InterceptClear implements CredentialVault {
  _InterceptClear(this.inner, this.onClear, this.denySubtitleRead);
  final bool denySubtitleRead;
  final CredentialVault inner;
  final Future<void> Function(CredentialVault) onClear;

  @override
  Future<void> clear() => onClear(inner);
  @override
  Future<T> read<T extends VaultSecret>(VaultKey<T> key) async {
    if (denySubtitleRead && key == VaultKey.openSubtitles) {
      throw VaultFailure.denied;
    }
    return inner.read(key);
  }

  @override
  Future<void> delete(VaultKey<VaultSecret> key) => inner.delete(key);
  @override
  Future<void> replace(VaultSecret candidate) => inner.replace(candidate);
  @override
  void close() => inner.close();
}

final class _SubtitleAuth implements SubtitleAuthenticator {
  final started = Completer<void>();
  final grant = Completer<OpenSubtitlesSession>();

  @override
  Future<OpenSubtitlesSession> authenticate(SubtitleLogin login) {
    if (!started.isCompleted) started.complete();
    return grant.future;
  }

  @override
  void cancel() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadHomeFonts);
  late Directory home;
  late FakeVaultStore store;
  late int requests;
  AccountHost open({
    Future<void> Function(CredentialVault)? onClear,
    bool denySubtitleRead = false,
    Future<void> Function()? onValidate,
  }) {
    final host = AccountHost(
      home,
      openVault: (id) => onClear == null
          ? store.open(id)
          : _InterceptClear(store.open(id), onClear, denySubtitleRead),
      connect: (policy) => ScopedNetworkClient(
        FakeNetworkTransport((_, _) async {
          requests++;
          await onValidate?.call();
          return NetworkResponse(
            200,
            NetworkHeaders({}),
            Stream.value(
              utf8.encode('{"user_info":{"status":"Active","auth":1}}'),
            ),
          );
        }),
        policy,
        NetworkLimits(maxRetries: 0),
      ),
    );
    addTearDown(host.close);
    return host;
  }

  setUp(() {
    home = Directory.systemTemp.createTempSync('startup-test-');
    addTearDown(() => home.deleteSync(recursive: true));
    store = FakeVaultStore();
    requests = 0;
  });

  test('stale sign-out cannot clear an active or replaced account', () async {
    final host = open();
    final vault = store.open(host.account);
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://example.invalid', 'fixture', 'test-only'),
    );
    expect(
      (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
      'SR110',
    );
    expect(await host.signIn.restore(), isA<SignedIn>());
    expect(
      (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
      'SR110',
    );
    store.failure = VaultFailure.failed;
    expect(await host.signIn.restore(), isA<SignInFailed>());
    store.failure = null;
    File('${home.path}/account.id')
        .writeAsStringSync(VaultAccount.generate().id);
    expect(
      (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
      'SR23',
    );
    await vault.read(VaultKey.login);
    expect(requests, 0);
  });

  test(
    'a pending wipe cannot switch installations or skip an unsafe entry',
    () async {
      final host = open();
      final marker = File(
        '${home.path}/${VaultAccount.generate().id}.signout.pending',
      );
      marker.createSync();
      expect((await host.signIn.restore() as ResetBlocked).code, 'SR13');
      expect(
        (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
        'SR13',
      );
      expect(marker.existsSync(), isTrue);
      expect(requests, 0);
    },
  );

  test(
    'a missing login after SI105 cannot be treated as a fresh install',
    () async {
      final host = open();
      store.failure = VaultFailure.failed;
      expect(
        (await host.signIn.restore() as SignInFailed).storage?.code,
        'SI105',
      );
      store.failure = null;
      expect(
        (await host.signIn.restore() as SignInFailed).storage?.code,
        'SI104',
      );
      expect(requests, 0);
    },
  );

  test(
    'an acknowledged but incomplete clear blocks setup after restart',
    () async {
      final host = open(onClear: (_) async {});
      final vault = store.open(host.account);
      addTearDown(vault.close);
      await vault.replace(GuideAddress('https://example.invalid/guide'));
      store.failure = VaultFailure.invalid;
      expect(await host.signIn.restore(), isA<SignInFailed>());
      store.failure = null;
      expect(
        (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
        'SR57',
      );
      final next = open();
      expect((await next.signIn.restore() as ResetBlocked).code, 'SR00');
      expect(
        await next.signIn(
          const Login('example.invalid', 'viewer', 'test-only'),
        ),
        isA<ResetBlocked>(),
      );
      expect(requests, 0);
      expect(await next.signIn.eraseAfterConfirmation(), isA<NeedsSetup>());
      await expectLater(
        vault.read(VaultKey.guide),
        throwsA(VaultFailure.missing),
      );
    },
  );

  for (final (scenario, clear, denyRead, code)
      in <(String, Future<void> Function(CredentialVault), bool, String)>[
        (
          'failed subtitle erase',
          (_) async => throw VaultFailure.failed,
          false,
          'SR45',
        ),
        ('subtitle session left behind', (_) async {}, false, 'SR57'),
        (
          'denied subtitle verification',
          (vault) => vault.clear(),
          true,
          'SR51',
        ),
      ]) {
    test(
      '$scenario blocks setup until cleanup succeeds after restart',
      () async {
        final host = open(onClear: clear, denySubtitleRead: denyRead);
        final vault = store.open(host.account);
        addTearDown(vault.close);
        await vault.replace(
          OpenSubtitlesSession('synthetic', DateTime.utc(2031)),
        );
        store.failure = VaultFailure.invalid;
        expect(await host.signIn.restore(), isA<SignInFailed>());
        store.failure = null;
        expect(
          (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
          code,
        );
        final next = open();
        expect((await next.signIn.restore() as ResetBlocked).code, 'SR00');
        expect(
          await next.signIn(
            const Login('example.invalid', 'viewer', 'test-only'),
          ),
          isA<ResetBlocked>(),
        );
        expect(requests, 0);
        expect(await next.signIn.eraseAfterConfirmation(), isA<NeedsSetup>());
        await expectLater(
          vault.read(VaultKey.openSubtitles),
          throwsA(VaultFailure.missing),
        );
        expect(await open().signIn.restore(), isA<NeedsSetup>());
      },
    );
  }

  test(
    'an unexpected library directory is never traversed or silently skipped',
    () async {
      final host = open();
      final obstruction = Directory('${home.path}/${host.account.id}.sqlite')
        ..createSync();
      final keep = File('${obstruction.path}/keep')
        ..writeAsStringSync('synthetic');
      store.failure = VaultFailure.invalid;
      expect(await host.signIn.restore(), isA<SignInFailed>());
      store.failure = null;
      expect(
        (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
        'SR33',
      );
      expect(keep.existsSync(), isTrue);
      expect(await open().signIn.restore(), isA<ResetBlocked>());
      expect(requests, 0);
    },
  );

  const candidate = Login('https://example.invalid', 'new-viewer', 'test-only');

  for (final settings in [false, true]) {
    test(
      'a stale prompt cannot clear a ${settings ? "Settings replacement" : "fresh sign-in"} during or after commit',
      () async {
        final stale = open(), owner = open();
        final vault = store.open(owner.account);
        addTearDown(vault.close);
        if (settings) {
          await vault.replace(
            ProviderCredentials(
              'https://example.invalid',
              'previous',
              'test-only',
              library: VaultAccount.generate(),
            ),
          );
        }
        store.failure = VaultFailure.failed;
        expect(await stale.signIn.restore(), isA<SignInFailed>());
        store.failure = null;
        expect(
          await owner.signIn.restore(),
          settings ? isA<SignedIn>() : isA<NeedsSetup>(),
        );
        expect(home.listSync().single.uri.pathSegments.last, 'account.id');
        final started = Completer<void>(), finish = Completer<void>();
        store.afterMutation = () async {
          started.complete();
          await finish.future;
        };
        final result = settings
            ? owner.editor.run(
                input: candidate,
                authorize: () async => null,
                current: () => true,
                consent: (_) async => false,
                confirm: (signingOut) async => !signingOut,
                committing: () {},
                clear: vault.clear,
              )
            : owner.signIn(candidate);
        await started.future;
        try {
          expect(
            (await stale.signIn.eraseAfterConfirmation() as ResetBlocked).code,
            'SR111',
          );
          expect((await open().signIn.restore() as ResetBlocked).code, 'SR111');
        } finally {
          finish.complete();
        }
        expect(
          await result,
          settings ? AccountChange.replaced : isA<SignedIn>(),
        );
        final keep = File('${home.path}/${owner.libraryId}.sqlite')
          ..writeAsStringSync('replacement');
        expect(
          (await stale.signIn.eraseAfterConfirmation() as ResetBlocked).code,
          'SR110',
        );
        expect(keep.readAsStringSync(), 'replacement');
        expect(
          (await vault.read(VaultKey.login)).library?.id == owner.libraryId,
          isTrue,
        );
        expect(await open().signIn.restore(), isA<SignedIn>());
        expect(requests, 1);
      },
    );
  }

  for (final during in [true, false]) {
    test(
      'validation cannot commit ${during ? "during" : "after"} another host reset',
      () async {
        final validating = Completer<void>(), validated = Completer<void>();
        final clearing = Completer<void>(), cleared = Completer<void>();
        final owner = open(
          onValidate: () async {
            validating.complete();
            await validated.future;
          },
        );
        final stale = open(
          onClear: (vault) async {
            clearing.complete();
            await cleared.future;
            await vault.clear();
          },
        );
        store.failure = VaultFailure.failed;
        expect(await stale.signIn.restore(), isA<SignInFailed>());
        store.failure = null;
        expect(await owner.signIn.restore(), isA<NeedsSetup>());
        final signIn = owner.signIn(candidate);
        await validating.future;
        final reset = stale.signIn.eraseAfterConfirmation();
        await clearing.future;
        if (!during) {
          cleared.complete();
          expect(await reset, isA<NeedsSetup>());
        }
        validated.complete();
        final result = await signIn as SignInFailed;
        expect(result.storage?.code, 'SI308');
        expect(() => owner.activePolicy, throwsA(SignInFailure.storage));
        if (during) {
          cleared.complete();
          expect(await reset, isA<NeedsSetup>());
        }
        expect(await open().signIn.restore(), isA<NeedsSetup>());
        expect(requests, 1);
      },
    );
  }

  group('subtitle account ownership', () {
    final original = OpenSubtitlesSession(
      'synthetic-original',
      DateTime.utc(2031),
    );
    final replacement = OpenSubtitlesSession(
      'synthetic-new',
      DateTime.utc(2032),
    );
    late AccountHost owner;
    late CredentialVault vault;
    late _SubtitleAuth auth;
    late ManageSubtitleAccount manager;
    late List<bool> changes;

    setUp(() async {
      owner = open();
      vault = store.open(owner.account);
      addTearDown(vault.close);
      await vault.replace(
        ProviderCredentials(
          'https://example.invalid',
          'fixture',
          'test-only',
          library: VaultAccount.generate(),
        ),
      );
      await vault.replace(original);
      expect(await owner.signIn.restore(), isA<SignedIn>());
      auth = _SubtitleAuth();
      changes = [];
      DateTime now() => DateTime.utc(2030);
      manager = ManageSubtitleAccount(
        StoredSubtitleAccount(
          vault,
          now,
          authenticator: auth,
          commit: owner.editor.bindSubtitleChanges!(),
        ),
        now,
        onCommit: changes.add,
      );
      addTearDown(manager.close);
    });

    Future<AccountHost> recovery({
      Future<void> Function(CredentialVault)? onClear,
    }) async {
      final host = open(onClear: onClear);
      store.failure = VaultFailure.failed;
      expect(await host.signIn.restore(), isA<SignInFailed>());
      store.failure = null;
      return host;
    }

    Future<DateTime?> change(
      bool remove, {
      Future<EditError?> Function()? authorize,
    }) => manager.change(
      login: remove ? null : const SubtitleLogin('fixture', 'test-only'),
      authorize: authorize ?? () async => null,
      current: () => true,
      committing: () {},
    );

    test(
      'relock during sign-in leaves the grant and other host generation intact',
      () async {
        // Establish an existing generation before a second host observes it.
        await change(true);
        await vault.replace(original);
        changes.clear();
        final other = open();
        expect(await other.signIn.restore(), isA<SignedIn>());
        final generation = File(
          '${home.path}/${owner.account.id}.signout.completed',
        );
        final before = generation.readAsStringSync();
        var current = true;
        final pending = manager.change(
          login: const SubtitleLogin('fixture', 'test-only'),
          authorize: () async => null,
          current: () => current,
          committing: () => fail('stale commit'),
        );
        await auth.started.future;
        current = false;
        auth.grant.complete(replacement);
        await expectLater(
          pending,
          throwsA(
            isA<SubtitleFailure>().having((e) => e.code, 'cancelled', 'OS203'),
          ),
        );
        expect(changes, isEmpty);
        expect(await vault.read(VaultKey.openSubtitles), same(original));
        expect(generation.readAsStringSync() == before, isTrue);
        expect(await other.signIn.restore(), isA<SignedIn>());
        expect(requests, 0);
      },
    );

    for (final remove in [false, true]) {
      final action = remove ? 'disconnect' : 'connect';
      final prefix = remove ? 'OS5' : 'OS4';

      test(
        '$action excludes reset through acknowledgement and retires stale prompts',
        () async {
          final stale = await recovery();
          final started = Completer<void>(), release = Completer<void>();
          store.afterMutation = () {
            started.complete();
            return release.future;
          };
          auth.grant.complete(replacement);
          final writing = change(remove);
          await started.future;
          try {
            expect(changes, [true]);
            expect(
              (await stale.signIn.eraseAfterConfirmation() as ResetBlocked)
                  .code,
              'SR111',
            );
            expect(
              (await open().signIn.restore() as ResetBlocked).code,
              'SR111',
            );
          } finally {
            release.complete();
          }
          expect(await writing, remove ? null : replacement.expiresAt);
          expect(changes, [true, false]);
          expect(
            (await stale.signIn.eraseAfterConfirmation() as ResetBlocked).code,
            'SR110',
          );
          expect(
            await manager.inspect(),
            remove ? null : replacement.expiresAt,
          );
          expect(await open().signIn.restore(), isA<SignedIn>());
          expect(requests, 0);
        },
      );

      test(
        '$action is blocked while reset clears the vault and while cleanup is pending',
        () async {
          final started = Completer<void>(), release = Completer<void>();
          final other = await recovery(
            onClear: (_) async {
              started.complete();
              await release.future;
              throw VaultFailure.failed;
            },
          );
          final reset = other.signIn.eraseAfterConfirmation();
          await started.future;
          auth.grant.complete(replacement);
          try {
            await expectLater(
              change(remove),
              throwsA(
                isA<SubtitleFailure>().having(
                  (e) => e.toString(),
                  'busy',
                  '${prefix}04',
                ),
              ),
            );
          } finally {
            release.complete();
          }
          expect((await reset as ResetBlocked).code, 'SR45');
          await expectLater(
            change(remove),
            throwsA(
              isA<SubtitleFailure>().having(
                (e) => e.toString(),
                'pending',
                '${prefix}25',
              ),
            ),
          );
          expect(changes, isEmpty);
          expect(await vault.read(VaultKey.openSubtitles), same(original));
          final retry = open();
          expect((await retry.signIn.restore() as ResetBlocked).code, 'SR00');
          expect(
            await retry.signIn.eraseAfterConfirmation(),
            isA<NeedsSetup>(),
          );
          await expectLater(
            vault.read(VaultKey.openSubtitles),
            throwsA(VaultFailure.missing),
          );
          expect(requests, 0);
        },
      );

      test(
        '$action stays bound to the original library after Settings replacement',
        () async {
          expect(
            await owner.editor.run(
              input: candidate,
              authorize: () async => null,
              current: () => true,
              consent: (_) async => false,
              confirm: (_) async => true,
              committing: () {},
              clear: vault.clear,
            ),
            AccountChange.replaced,
          );
          await vault.replace(replacement);
          auth.grant.complete(original);
          await expectLater(change(remove), throwsA(EditIssue.changed));
          expect(changes, isEmpty);
          expect(await vault.read(VaultKey.openSubtitles), same(replacement));
        },
      );

      test('late $action cannot change a newly installed session', () async {
        final other = await recovery();
        final checking = Completer<void>(),
            authorized = Completer<EditError?>();
        final pending = change(
          remove,
          authorize: () {
            checking.complete();
            return remove ? authorized.future : Future.value(null);
          },
        );
        await (remove ? checking.future : auth.started.future);
        expect(await other.signIn.eraseAfterConfirmation(), isA<NeedsSetup>());
        expect(await other.signIn(candidate), isA<SignedIn>());
        await vault.replace(replacement);
        auth.grant.complete(original);
        authorized.complete(null);
        await expectLater(pending, throwsA(EditIssue.changed));
        expect(changes, isEmpty);
        expect(await vault.read(VaultKey.openSubtitles), same(replacement));
        expect(await open().signIn.restore(), isA<SignedIn>());
        expect(requests, 1);
      });
    }
  });

  test('a second host cannot erase a fresh account after another host completes reset', () async {
    final stale = open(), owner = open();
    final vault = store.open(owner.account);
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials('https://example.invalid', 'old', 'test-only'),
    );
    store.failure = VaultFailure.failed;
    expect(await stale.signIn.restore(), isA<SignInFailed>());
    expect(await owner.signIn.restore(), isA<SignInFailed>());
    store.failure = null;
    expect(await owner.signIn.eraseAfterConfirmation(), isA<NeedsSetup>());
    expect(
      await owner.signIn(
        const Login('https://example.invalid', 'new-viewer', 'test-only'),
      ),
      isA<SignedIn>(),
    );
    final keep = File('${home.path}/${owner.libraryId}.sqlite')
      ..writeAsStringSync('replacement');
    expect(
      (await stale.signIn.eraseAfterConfirmation() as ResetBlocked).code,
      'SR110',
    );
    expect(keep.readAsStringSync(), 'replacement');
    expect(
      (await vault.read(VaultKey.login)).library?.id == owner.libraryId,
      isTrue,
    );
    final reopened = open();
    expect(await reopened.signIn.restore(), isA<SignedIn>());
    expect(reopened.libraryId == owner.libraryId, isTrue);
    expect(requests, 1);
  });

  test(
    'simultaneous confirmations cannot race an outstanding vault clear',
    () async {
      final started = Completer<void>(), finish = Completer<void>();
      var clears = 0;
      final first = open(
        onClear: (vault) async {
          clears++;
          started.complete();
          await finish.future;
          await vault.clear();
        },
      );
      final second = open(
        onClear: (vault) async {
          clears++;
          await vault.clear();
        },
      );
      store.failure = VaultFailure.failed;
      expect(await first.signIn.restore(), isA<SignInFailed>());
      expect(await second.signIn.restore(), isA<SignInFailed>());
      store.failure = null;
      final clearing = first.signIn.eraseAfterConfirmation();
      await started.future;
      try {
        expect(
          (await second.signIn.eraseAfterConfirmation() as ResetBlocked).code,
          'SR111',
        );
        expect(
          await second.signIn(
            const Login('example.invalid', 'other', 'test-only'),
          ),
          isA<ResetBlocked>(),
        );
        expect(clears, 1);
        expect(requests, 0);
      } finally {
        finish.complete();
      }
      expect(await clearing, isA<NeedsSetup>());
      expect(
        (await second.signIn.eraseAfterConfirmation() as ResetBlocked).code,
        'SR110',
      );
      expect(clears, 1);
    },
  );

  if (!Platform.isWindows) {
    for (final during in [false, true]) {
      test(
        'refuse a linked root ${during ? "during clear" : "before deletion"}',
        () async {
          final target = Directory.systemTemp.createTempSync('linked-test-');
          final original = Directory('${home.path}-original');
          final link = Link(home.path);
          addTearDown(() {
            if (link.existsSync()) link.deleteSync();
            if (original.existsSync()) original.renameSync(home.path);
            target.deleteSync(recursive: true);
          });
          void swap() {
            home.renameSync(original.path);
            link.createSync(target.path);
          }

          final host = open(
            onClear: (vault) async {
              await vault.clear();
              if (during) swap();
            },
          );
          final id = host.account.id;
          File('${target.path}/account.id').writeAsStringSync(id);
          final protected = File('${target.path}/$id.sqlite')
            ..writeAsStringSync('untouched');
          final marker = File('${target.path}/$id.signout.pending');
          if (during) marker.writeAsStringSync('original');
          store.failure = VaultFailure.failed;
          expect(await host.signIn.restore(), isA<SignInFailed>());
          store.failure = null;
          if (!during) swap();
          expect(
            (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
            during ? 'SR53' : 'SR13',
          );
          expect(
            () =>
                AccountHost(Directory('${home.path}/'), openVault: store.open),
            throwsA(VaultFailure.invalid),
          );
          expect(protected.readAsStringSync(), 'untouched');
          expect(marker.existsSync(), during);
          if (during) {
            expect(marker.readAsStringSync(), 'original');
            expect(
              File('${original.path}/$id.signout.pending').existsSync(),
              isTrue,
            );
          }
          expect(requests, 0);
        },
      );
    }
  }

  test(
    'a handle changed during clear leaves the pending marker intact',
    () async {
      final host = open(
        onClear: (vault) async {
          await vault.clear();
          File('${home.path}/account.id')
              .writeAsStringSync(VaultAccount.generate().id);
        },
      );
      store.failure = VaultFailure.failed;
      expect(await host.signIn.restore(), isA<SignInFailed>());
      store.failure = null;
      expect(
        (await host.signIn.eraseAfterConfirmation() as ResetBlocked).code,
        'SR53',
      );
      expect((await open().signIn.restore() as ResetBlocked).code, 'SR13');
      expect(requests, 0);
    },
  );

  for (final (cause, code, guidance) in [
    (VaultFailure.denied, 'SR51', 'Allow storage access'),
    (VaultFailure.inaccessible, 'SR52', 'Unlock secure storage'),
    (VaultFailure.closed, 'SR56', 'Reopen Guidecast'),
    (StateError('private-marker'), 'SR49', 'request help'),
  ]) {
    testWidgets('secure cleanup retains redacted stage and cause $code', (
      tester,
    ) async {
      final host = open(
        onClear: (vault) async {
          if (cause is! VaultFailure) throw cause;
          await vault.clear();
          store.failure = cause;
        },
      );
      store.failure = VaultFailure.failed;
      await tester.pumpWidget(
        GcApp(
          home: GuidecastRoot(signIn: host.signIn, onClose: host.close),
        ),
      );
      await tester.pumpAndSettle();
      store.failure = null;
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Erase and sign out'));
      await tester.pumpAndSettle();
      expect(find.textContaining('($code)'), findsOneWidget);
      expect(find.textContaining(guidance), findsOneWidget);
      expect(find.textContaining('private-marker'), findsNothing);
      expect(find.byType(GcPasswordField), findsNothing);
      expect(find.text('Resume sign-out'), findsOneWidget);
      expect(requests, 0);
    });
  }

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform unreadable startup login, cancellation, interrupted reset and fresh sign-in',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final seed = open();
        final vault = store.open(seed.account);
        addTearDown(vault.close);
        final id = VaultAccount.generate();
        await vault.replace(
          ProviderCredentials(
            'https://example.invalid',
            'fixture',
            'test-only',
            library: id,
          ),
        );
        await vault.replace(GuideAddress('https://example.invalid/guide'));
        await vault.replace(
          OpenSubtitlesSession('synthetic', DateTime.utc(2031)),
        );
        await vault.replace(
          PinVerifier(
            base64Encode(List.filled(16, 1)),
            base64Encode(List.filled(32, 2)),
            600000,
          ),
        );
        final path = '${home.path}/${id.id}.sqlite';
        final file = File(path);
        final key = ProgressKey.movie('1');
        final group = LibraryKey(LibraryKind.movies, 'private');
        void publish(LocalDatabase db) {
          db.beginSection(LibraryKind.movies)
            ..stage([
              GroupRow(group.id, 'Protected'),
              ListingRow('1', 'Hidden fixture', groups: [group.id]),
            ])
            ..commit();
        }

        final db = openLocalDatabase(path);
        publish(db);
        db.setProtected(group, enabled: true);
        db.save(key.listing, enabled: true);
        db.progress.markWatched(key, DateTime.utc(2026));
        db.close();
        final sidecars = [
          for (final suffix in ['-wal', '-shm', '-journal'])
            File('$path$suffix')..writeAsStringSync('fixture'),
        ];
        final other = File('${home.path}/keep.sqlite')
          ..writeAsStringSync('other');
        final install = File('${home.path}/${seed.account.id}.sqlite')
          ..writeAsStringSync('legacy');
        final original = file.readAsBytesSync();
        store.failure = VaultFailure.failed;

        Future<void> show(AccountHost host) async {
          await tester.pumpWidget(
            GcApp(
              tv: tv,
              home: GuidecastRoot(signIn: host.signIn, onClose: host.close),
            ),
          );
          await tester.pumpAndSettle();
        }

        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
          expect(find.text('Hidden fixture'), findsNothing);
        }

        Future<void> capture(String state) async {
          final dir = Platform.environment['GUIDECAST_EVIDENCE'];
          if (dir == null) return;
          final shot = captureImage(tester.element(find.byType(GcApp)));
          await tester.runAsync(() async {
            final image = await shot;
            final bytes = (await image.toByteData())!.buffer.asUint8List();
            image.dispose();
            await File('$dir/$platform-$state.rgba.gz')
                .writeAsBytes(gzip.encode(bytes));
          });
        }

        void expectResetWarning() {
          expect(
            find.textContaining('saved login, subtitle session, PIN'),
            findsOneWidget,
          );
          expect(find.text('Erase and sign out'), findsOneWidget);
          final focus = FocusManager.instance.primaryFocus!.context!;
          expect(
            find.descendant(
              of: find.byWidget(focus.widget),
              matching: find.text('Cancel'),
            ),
            findsOneWidget,
          );
        }

        final activate = tv
            ? LogicalKeyboardKey.select
            : LogicalKeyboardKey.enter;
        final next = tv ? LogicalKeyboardKey.arrowDown : LogicalKeyboardKey.tab;
        final initial = open();
        await show(initial);
        expect(find.textContaining('SI105'), findsOneWidget);
        await press(activate);
        expect(find.textContaining('SI105'), findsOneWidget);
        await press(next);
        await capture('recovery');
        await press(activate);
        expectResetWarning();
        await capture('confirm');
        // Select on the default action must cancel.
        await press(activate);
        expect(find.textContaining('SI105'), findsOneWidget);
        await press(next);
        await press(activate);
        await press(next);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.textContaining('SI105'), findsOneWidget);
        expect(file.readAsBytesSync(), original);
        expect(install.existsSync(), isTrue);
        expect(
          home.listSync().any((entry) => entry.path.contains('.signout.')),
          isFalse,
        );
        store.failure = null;
        expect((await vault.read(VaultKey.login)).library?.id == id.id, isTrue);
        await vault.read(VaultKey.verifier);
        await vault.read(VaultKey.openSubtitles);
        store.failure = VaultFailure.inaccessible;
        await press(next);
        await press(activate);
        await press(next);
        await press(activate);
        expect(find.textContaining('SR47'), findsOneWidget);
        await capture('failed');
        expect(find.byType(GcPasswordField), findsNothing);
        expect(file.existsSync(), isFalse);
        expect(install.existsSync(), isFalse);
        expect(sidecars.every((f) => !f.existsSync()), isTrue);
        expect(other.existsSync(), isTrue);
        expect(() => initial.activePolicy, throwsA(SignInFailure.storage));

        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        final restarted = open();
        store.failure = null;
        await show(restarted);
        expect(find.textContaining('SR00'), findsOneWidget);
        expect(find.byType(GcPasswordField), findsNothing);
        await capture('resume');
        await press(activate);
        expectResetWarning();
        await press(activate);
        expect(find.textContaining('SR00'), findsOneWidget);
        await press(activate);
        await press(next);
        await press(activate);
        expect(find.text('Sign in to Guidecast'), findsOneWidget);
        expect(requests, 0);
        for (final slot in [
          VaultKey.login,
          VaultKey.verifier,
          VaultKey.guide,
          VaultKey.openSubtitles,
        ]) {
          await expectLater(vault.read(slot), throwsA(VaultFailure.missing));
        }
        await tester.enterText(
          find.byType(GcTextField).first,
          'https://example.invalid',
        );
        await tester.enterText(find.byType(GcTextField).last, 'new-viewer');
        await tester.enterText(find.byType(GcPasswordField), 'test-only');
        await tester.pumpAndSettle();
        await press(next);
        await press(activate);
        expect(requests, 1);
        expect(find.byType(GuidecastNavigation), findsOneWidget);
        expect(restarted.libraryId == id.id, isFalse);
        final fresh = openLocalDatabase(
          '${home.path}/${restarted.libraryId}.sqlite',
        );
        addTearDown(fresh.close);
        publish(fresh);
        expect(fresh.groupAccess(group), GroupAccess.normal);
        expect(fresh.isSaved(key.listing), isFalse);
        expect(fresh.progress.read(key), isNull);
      },
    );
  }
}
