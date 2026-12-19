import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:account_application/account_application.dart';
import 'package:account_domain/account_domain.dart';
import 'package:account_presentation/account_presentation.dart';
import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';

class _Fake implements AccountRepository {
  int requests = 0;
  bool restored = false;
  bool denied = false;
  bool accessDenied = false;
  LoginStorageError? storage;
  bool cancelled = false;
  SignInFailure? failure;
  Completer<void>? pending;
  bool accepted = false;

  @override
  Future<void> authenticate(
    ProviderLogin login, {
    String? approvedOrigin,
  }) async {
    requests++;
    accepted =
        login.password == ' secret ' &&
        login.username == 'example-user' &&
        login.insecureOrigin == approvedOrigin;
    if (storage case final problem?) throw problem;
    if (failure case final reason?) throw reason;
    await pending?.future;
  }

  @override
  Future<bool> restore() async {
    if (storage case final problem?) throw problem;
    if (accessDenied) throw SignInFailure.accessDenied;
    if (denied) throw SignInFailure.storage;
    return restored;
  }

  @override
  void cancel() => cancelled = true;
}

class _Trace extends BlocObserver {
  final lines = <String>[];
  @override
  void onEvent(Bloc<dynamic, dynamic> bloc, Object? event) {
    super.onEvent(bloc, event);
    lines.add('$event');
  }

  @override
  void onChange(BlocBase<dynamic> bloc, Change<dynamic> change) {
    super.onChange(bloc, change);
    lines.add('$change');
  }
}

Future<ByteData> font(String name) async => ByteData.sublistView(
  await File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
  ).readAsBytes(),
);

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
  late _Fake repo;
  late AccountBloc bloc;
  late _Trace trace;
  setUp(() {
    final original = Bloc.observer;
    Bloc.observer = trace = _Trace();
    addTearDown(() => Bloc.observer = original);
    repo = _Fake();
    addTearDown(() async {
      if (!bloc.isClosed) await bloc.close();
    });
  });
  const input = Login(
    'http://example.test:88/secret-route',
    'example-user',
    ' secret ',
  );
  test(
    'serial states, one-shot consent, retry and observer redaction',
    () async {
      bloc = AccountBloc(SignIn(repo));
      final phases = <AccountPhase>[];
      final effects = <AccountEffect>[];
      bloc.stream.listen((state) => phases.add(state.phase));
      bloc.effects.listen(effects.add);
      bloc.add(Restore());
      await Future<void>.delayed(Duration.zero);
      bloc.submit(input);
      bloc.submit(input);
      await Future<void>.delayed(Duration.zero);
      expect((effects.single as ConfirmHttp).origin, 'http://example.test:88');
      expect(repo.requests, 0);
      repo.failure = SignInFailure.rejected;
      bloc.add(Consent(true));
      bloc.add(Consent(true));
      await Future<void>.delayed(Duration.zero);
      expect(repo.requests, 1);
      expect((effects.last as FocusField).field, AccountFocus.password);
      expect(bloc.state.failure, SignInFailure.rejected);
      repo.failure = null;
      bloc.submit(const Login('example.test', 'example-user', ' secret '));
      await Future<void>.delayed(Duration.zero);
      expect(phases, [
        AccountPhase.opening,
        AccountPhase.editing,
        AccountPhase.checking,
        AccountPhase.confirming,
        AccountPhase.checking,
        AccountPhase.editing,
        AccountPhase.checking,
        AccountPhase.ready,
      ]);
      expect(effects.length, 2);
      expect(trace.lines, isNotEmpty);
      expect(
        '${trace.lines} $effects',
        isNot(matches('secret|example-user|example.test')),
      );
    },
  );

  test('closing cancels pending work and ignores its late result', () async {
    bloc = AccountBloc(SignIn(repo));
    repo.pending = Completer<void>();
    bloc.add(Restore());
    await Future<void>.delayed(Duration.zero);
    bloc.submit(const Login('example.test', 'example-user', ' secret '));
    await Future<void>.delayed(Duration.zero);
    await bloc.close();
    expect(repo.cancelled, isTrue);
    repo.pending!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(bloc.state.phase, AccountPhase.checking);
  });

  Future<void> show(
    WidgetTester tester, {
    bool tv = false,
    bool usesKeychain = true,
  }) async {
    bloc = AccountBloc(SignIn(repo));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = tv
        ? const Size(1280, 720)
        : const Size(1024, 768);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      GcApp(
        tv: tv,
        home: SignInPage(bloc: bloc, usesKeychain: usesKeychain),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> enter(WidgetTester tester, String address) async {
    await tester.enterText(find.byType(GcTextField).first, address);
    await tester.enterText(find.byType(GcTextField).last, 'example-user');
    await tester.enterText(find.byType(GcPasswordField), ' secret ');
    await tester.pumpAndSettle();
  }

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    final next = tv ? LogicalKeyboardKey.arrowDown : LogicalKeyboardKey.tab;
    final activate = tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter;
    for (final denied in [true, false]) {
      testWidgets(
        '$platform Keychain recovery keeps the storage code (denied $denied)',
        (tester) async {
          repo.storage = LoginStorageError(
            LoginStorageStep.restore,
            denied ? LoginStorageCause.denied : LoginStorageCause.unavailable,
          );
          await show(tester, tv: tv, usesKeychain: true);
          expect(
            find.textContaining(denied ? '(SI101)' : '(SI102)'),
            findsOneWidget,
          );
          expect(
            find.textContaining(
              denied ? 'Allow Keychain access' : 'Unlock your login keychain',
            ),
            findsOneWidget,
          );
          expect(find.text('Sign in again'), findsOneWidget);
          expect(
            tester
                .widget<GcButton>(find.byType(GcButton).first)
                .focusNode!
                .hasFocus,
            isTrue,
          );
          expect(repo.requests, 0);
        },
      );
    }

    for (final entry in [
      (LoginStorageCause.keyAccess, 'SI119', 'Unlock your device'),
      (LoginStorageCause.decode, 'SI124', 'Keep your app data'),
      (LoginStorageCause.fileRead, 'SI114', 'Check available device storage'),
      (LoginStorageCause.channel, 'SI110', 'Reopen Guidecast'),
      (LoginStorageCause.fileDenied, 'SI113', 'Unlock your device profile'),
    ]) {
      testWidgets('$platform offline login recovery ${entry.$2}', (
        tester,
      ) async {
        repo.storage = LoginStorageError(LoginStorageStep.restore, entry.$1);
        await show(tester, tv: tv, usesKeychain: false);
        expect(find.textContaining(entry.$2), findsOneWidget);
        expect(find.textContaining(entry.$3), findsOneWidget);
        expect(find.text('Sign in again'), findsNothing);
        expect(
          tester.widget<GcButton>(find.byType(GcButton)).focusNode!.hasFocus,
          isTrue,
        );
        repo.storage = null;
        repo.restored = true;
        await tester.sendKeyEvent(activate);
        await tester.pumpAndSettle();
        expect(bloc.state.phase, AccountPhase.ready);
        expect(repo.requests, 0);
      });
    }
    testWidgets('$platform damaged login does not offer an identity change', (
      tester,
    ) async {
      repo.storage = const LoginStorageError(
        LoginStorageStep.restore,
        LoginStorageCause.invalid,
      );
      await show(tester, tv: tv, usesKeychain: false);
      expect(find.textContaining('(SI103)'), findsOneWidget);
      expect(find.text('Sign in again'), findsNothing);
      expect(find.textContaining('Keep your app data'), findsOneWidget);
      expect(repo.requests, 0);
    });

    testWidgets('$platform sign-in failure retains only safe stage and cause', (
      tester,
    ) async {
      await show(tester, tv: tv, usesKeychain: false);
      await enter(tester, 'example.test');
      repo.storage = const LoginStorageError(
        LoginStorageStep.save,
        LoginStorageCause.denied,
      );
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();
      expect(find.textContaining('save your login'), findsOneWidget);
      expect(find.textContaining('(SI301)'), findsOneWidget);
      expect(
        trace.lines.join(),
        isNot(matches('secret|example-user|example.test')),
      );
    });
    testWidgets('$platform cleanup and unknown causes remain distinguishable', (
      tester,
    ) async {
      repo.storage = const LoginStorageError(
        LoginStorageStep.cleanup,
        LoginStorageCause.pending,
      );
      await show(tester, tv: tv, usesKeychain: false);
      expect(find.textContaining('(SI407)'), findsOneWidget);
      expect(find.text('Sign in again'), findsNothing);
      repo.storage = null;
      repo.denied = true;
      await tester.sendKeyEvent(activate);
      await tester.pumpAndSettle();
      expect(find.textContaining('(SI199)'), findsOneWidget);
      expect(repo.requests, 0);
    });
    for (final denied in [true, false]) {
      testWidgets(
        '$platform device storage recovery gives relevant guidance (denied $denied)',
        (tester) async {
          repo.accessDenied = denied;
          repo.denied = !denied;
          repo.storage = LoginStorageError(
            LoginStorageStep.restore,
            denied ? LoginStorageCause.denied : LoginStorageCause.unavailable,
          );
          await show(tester, tv: tv, usesKeychain: false);
          expect(
            find.textContaining(denied ? '(SI101)' : '(SI102)'),
            findsOneWidget,
          );
          expect(
            find.textContaining(RegExp('keychain', caseSensitive: false)),
            findsNothing,
          );
          expect(
            find.textContaining(
              denied ? 'Your library is still saved' : 'Unlock your device',
            ),
            findsOneWidget,
          );
          expect(
            find.text('Sign in again'),
            denied ? findsOneWidget : findsNothing,
          );
          expect(
            tester
                .widget<GcButton>(find.byType(GcButton).first)
                .focusNode!
                .hasFocus,
            isTrue,
          );
          await tester.sendKeyEvent(activate);
          await tester.pumpAndSettle();
          expect(bloc.state.phase, AccountPhase.recovery);
          expect(repo.requests, 0);
          if (denied) {
            await tester.sendKeyEvent(next);
            await tester.pumpAndSettle();
            await tester.sendKeyEvent(activate);
            await tester.pumpAndSettle();
            expect(find.byType(GcPasswordField), findsOneWidget);
          }
        },
      );
    }
    testWidgets(
      '$platform saved login denial offers sign-in and offline retry',
      (tester) async {
        repo.accessDenied = true;
        await show(tester, tv: tv);
        expect(find.text('Sign in again'), findsOneWidget);
        expect(find.byType(GcPasswordField), findsNothing);
        await expectLater(
          find.byType(GcApp),
          matchesGoldenFile('goldens/${platform}_denied.png'),
        );
        await tester.sendKeyEvent(next);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(activate);
        await tester.pumpAndSettle();
        expect(bloc.state.recovering, isTrue);
        expect(
          tester
              .widget<GcTextField>(find.byType(GcTextField).first)
              .focusNode!
              .hasFocus,
          isTrue,
        );
        await expectLater(
          find.byType(GcApp),
          matchesGoldenFile('goldens/${platform}_reauth.png'),
        );
        await enter(tester, input.address);
        await tester.tap(find.text('Sign in'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Go back'));
        await tester.pumpAndSettle();
        expect(bloc.state.recovering, isTrue);
        expect(repo.requests, 0);
        if (tv) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        }
        await tester.pumpAndSettle();
        expect(bloc.state.phase, AccountPhase.recovery);
        expect(find.byType(GcPasswordField), findsNothing);
        repo.accessDenied = false;
        repo.restored = true;
        await tester.sendKeyEvent(activate);
        await tester.pumpAndSettle();
        expect(bloc.state.phase, AccountPhase.ready);
        expect(repo.requests, 0);
      },
    );

    testWidgets(
      '$platform manual sign-in keeps recovery through a rejected login',
      (tester) async {
        repo.accessDenied = true;
        await show(tester, tv: tv);
        await tester.tap(find.text('Sign in again'));
        await tester.pumpAndSettle();
        await enter(tester, 'example.test');
        repo.failure = SignInFailure.rejected;
        await tester.tap(find.text('Sign in'));
        await tester.pumpAndSettle();
        expect(repo.requests, 1);
        expect(bloc.state.recovering, isTrue);
        expect(find.text('Back'), findsOneWidget);
        repo.failure = null;
        await tester.tap(find.text('Try again'));
        await tester.pumpAndSettle();
        expect(repo.requests, 2);
        expect(bloc.state.phase, AccountPhase.ready);
        expect(find.byType(GcPasswordField), findsNothing);
        expect(
          trace.lines.join(),
          isNot(matches('secret|example-user|example.test')),
        );
      },
    );

    testWidgets('$platform recovery keeps focus and retries offline', (
      tester,
    ) async {
      repo.denied = true;
      await show(tester, tv: tv);
      expect(find.textContaining('login keychain'), findsOneWidget);
      expect(find.byType(GcPasswordField), findsNothing);
      expect(
        tester.widget<GcButton>(find.byType(GcButton)).focusNode!.hasFocus,
        isTrue,
      );
      await expectLater(
        find.byType(GcApp),
        matchesGoldenFile('goldens/${platform}_recovery.png'),
      );
      await tester.sendKeyEvent(activate);
      await tester.pumpAndSettle();
      expect(bloc.state.phase, AccountPhase.recovery);
      repo.denied = false;
      repo.restored = true;
      await tester.sendKeyEvent(activate);
      await tester.pumpAndSettle();
      expect(repo.requests, 0);
      expect(bloc.state.phase, AccountPhase.ready);
    });

    testWidgets('$platform form and consent focus, no traffic on refusal', (
      tester,
    ) async {
      await show(tester, tv: tv);
      for (var step = 0; step < 3; step++) {
        await tester.sendKeyEvent(next);
        await tester.pumpAndSettle();
      }
      expect(
        tester.widget<GcButton>(find.byType(GcButton)).focusNode!.hasFocus,
        isTrue,
      );
      await expectLater(
        find.byType(GcApp),
        matchesGoldenFile('goldens/$platform.png'),
      );
      // Drive an opaque intent without putting secrets in image evidence.
      bloc.submit(input);
      await tester.pumpAndSettle();
      expect(find.text('Go back'), findsOneWidget);
      expect(find.textContaining('secret-route'), findsNothing);
      await expectLater(
        find.byType(GcApp),
        matchesGoldenFile('goldens/${platform}_consent.png'),
      );
      await tester.sendKeyEvent(activate);
      await tester.pumpAndSettle();
      expect(repo.requests, 0);
      expect(bloc.state.phase, AccountPhase.editing);
      expect(
        tester
            .widget<GcTextField>(find.byType(GcTextField).first)
            .focusNode!
            .hasFocus,
        isTrue,
      );
      await enter(tester, input.address);
      await tester.sendKeyEvent(next);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(activate);
      await tester.pumpAndSettle();
      expect(find.text('Allow HTTP'), findsOneWidget);
      await tester.sendKeyEvent(next);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(activate);
      await tester.pumpAndSettle();
      expect(repo.requests, 1);
      expect(repo.accepted, isTrue);
      expect(find.byType(GcPasswordField), findsNothing);
      expect(bloc.state.phase, AccountPhase.ready);
    });
  }

  testWidgets(
    'pointer retry keeps editable input and focuses password on denial',
    (tester) async {
      repo.failure = SignInFailure.rejected;
      await show(tester);
      await enter(tester, 'example.test');
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Sign-in rejected'), findsOneWidget);
      expect(
        tester
            .widget<GcPasswordField>(find.byType(GcPasswordField))
            .focusNode!
            .hasFocus,
        isTrue,
      );
      expect(find.text('example-user'), findsOneWidget);
      repo.failure = null;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(repo.accepted, isTrue);
      expect(repo.requests, 2);
      expect(bloc.state.phase, AccountPhase.ready);
    },
  );

  testWidgets(
    'vault denial cannot become first launch or discard a stored login',
    (tester) async {
      repo.denied = true;
      await show(tester);
      expect(find.byType(GcPasswordField), findsNothing);
      repo.denied = false;
      repo.restored = true;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(repo.requests, 0);
      expect(bloc.state.phase, AccountPhase.ready);
    },
  );
}
