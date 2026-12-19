import 'dart:async';

import 'package:protection_application/protection_application.dart';
import 'package:protection_domain/protection_domain.dart';
import 'package:test/test.dart';

class Store implements ProtectionStore {
  final grants = <GroupId>{};
  final protected = <GroupId>{};
  String? synthetic;
  Completer<bool>? delayed;
  @override
  Attempts attempts = (failures: 0, retryAfter: null);
  @override
  void record(Attempts value) => attempts = value;
  bool failRead = false;
  @override
  bool accessible(GroupId item) {
    if (failRead) throw PinCause.storage;
    return access(item) != Access.locked;
  }

  @override
  Access access(GroupId group) => !protected.contains(group)
      ? Access.unprotected
      : grants.contains(group)
      ? Access.unlocked
      : Access.locked;
  @override
  void protect(GroupId group, {required bool enabled}) {
    grants.remove(group);
    enabled ? protected.add(group) : protected.remove(group);
  }

  @override
  void grant(GroupId group) {
    grants.add(group);
  }

  Object? relockError;
  @override
  void relock() {
    if (relockError case final error?) throw error;
    grants.clear();
  }

  @override
  Future<bool> configured() async => synthetic != null;
  @override
  Future<bool> matches(String pin) =>
      delayed?.future ?? Future.value(pin == synthetic);
  final deriving = Completer<void>();
  Completer<void>? ready;
  @override
  Future<bool> replace(String pin, {required bool Function() current}) async {
    if (!deriving.isCompleted) deriving.complete();
    await ready?.future;
    if (!current()) return false;
    synthetic = pin;
    return true;
  }
}

class _BrokenStore extends Store {
  _BrokenStore(this.stage, this.error);
  final PinStep stage;
  final Object error;
  @override
  Future<bool> configured() async {
    if (stage == PinStep.inspect) throw error;
    return true;
  }

  @override
  Attempts get attempts {
    if (stage == PinStep.attempts) throw error;
    return super.attempts;
  }

  @override
  Future<bool> matches(String pin) async {
    if (stage == PinStep.verify) throw error;
    return stage == PinStep.resetAttempts;
  }

  @override
  void record(Attempts value) => throw error;
}

void main() {
  test('account PIN errors retain only stage and typed cause', () async {
    for (final (step, error, code) in <(PinStep, Object, String)>[
      (PinStep.inspect, PinCause.denied, 'AC2101'),
      (PinStep.inspect, PinCause.missing, 'AC2103'),
      (PinStep.attempts, PinCause.busy, 'AC2212'),
      (PinStep.verify, PinCause.invalid, 'AC2304'),
      (PinStep.verify, StateError('sensitive synthetic marker'), 'AC2399'),
      (PinStep.recordFailure, PinCause.storage, 'AC2415'),
      (PinStep.resetAttempts, PinCause.closedDatabase, 'AC2513'),
    ]) {
      final policy = ManageProtection(_BrokenStore(step, error), stop: () {});
      await expectLater(
        policy.authorizeAccount('1234'),
        throwsA(
          isA<PinFailure>()
              .having((f) => f.step, 'step', step)
              .having((f) => f.toString(), 'redacted diagnostic', code),
        ),
      );
      expect(policy.pending, isNull);
      policy.close();
    }
  });
  const a = (family: Family.movies, id: 'a'),
      b = (family: Family.movies, id: 'b');
  const setup = (action: Action.setPin, group: null),
      change = (action: Action.changePin, group: null);
  const open = (action: Action.unlock, group: a);
  var now = DateTime.utc(2026);
  late Store store;
  late ManageProtection policy;
  ManageProtection session() =>
      ManageProtection(store, stop: () {}, now: () => now);
  setUp(() {
    store = Store();
    policy = session();
  });
  tearDown(() => policy.close());
  test('continuation rechecks every lock while new opens stay suspended', () {
    store.protected.addAll([a, b]);
    store.grants.addAll([a, b]);
    policy.background(policy.relock);
    expect(policy.mayOpen(a, [a]), isFalse);
    expect(policy.mayContinue(a, [a, b]), isTrue);
    store.grants.remove(b);
    expect(policy.mayContinue(a, [a, b]), isFalse);
    store.failRead = true;
    expect(policy.mayContinue(a, [a]), isFalse);
    store.failRead = false;
    expect(policy.resume(), isFalse);
    expect(policy.mayOpen(a, [a]), isTrue);
    policy.close();
    expect(policy.mayContinue(a, [a]), isFalse);
  });

  test('expired access is checked before paint and consumed only once', () {
    store.protected.add(a);
    store.grants.add(a);
    policy.background(policy.relock);
    now = now.add(const Duration(minutes: 4));
    expect(policy.checkExpiry(), isFalse);
    policy.background(policy.relock);
    now = now.add(const Duration(minutes: 1));
    expect(policy.checkExpiry(), isTrue);
    expect(policy.relock(playing: a), isFalse);
    expect(policy.access(a), Access.locked);
    expect(policy.mayOpen(b, []), isFalse);
    expect(policy.checkExpiry(), isFalse);
    expect(policy.resume(), isFalse);
    expect(policy.mayOpen(b, []), isTrue);
  });

  test('only verified unrestricted playback survives grant expiry', () {
    var stopped = 0;
    final access = ManageProtection(store, stop: () => stopped++);
    addTearDown(access.close);
    store.protected.add(a);
    store.grants.add(a);
    expect(access.relock(playing: b), isTrue);
    expect(access.access(a), Access.locked);
    expect(stopped, 0);
    store.grants.add(a);
    expect(access.relock(playing: a), isFalse);
    expect(stopped, 1);
    store.grants.add(a);
    store.failRead = true;
    expect(access.relock(playing: b), isFalse);
    expect(stopped, 2);
    expect(access.access(a), Access.locked);
    store.failRead = false;
    expect(access.mayOpen(b, []), isTrue);
    access.relock();
    expect(stopped, 3);
  });

  test('relock stops on every write failure and exposes only a safe code', () {
    var stopped = 0;
    final access = ManageProtection(store, stop: () => stopped++);
    addTearDown(access.close);
    store.protected.add(a);
    for (final (error, cause, code) in [
      (PinCause.invalidDatabase, PinCause.invalidDatabase, 'AC2611'),
      (PinCause.busy, PinCause.busy, 'AC2612'),
      (PinCause.closedDatabase, PinCause.closedDatabase, 'AC2613'),
      (PinCause.finished, PinCause.finished, 'AC2614'),
      (PinCause.storage, PinCause.storage, 'AC2615'),
      (PinCause.migration, PinCause.migration, 'AC2616'),
      (StateError('private synthetic marker'), PinCause.unknown, 'AC2699'),
    ]) {
      store.grants.add(a);
      store.relockError = error;
      final before = stopped;
      expect(
        () => access.relock(playing: b),
        throwsA(
          isA<PinFailure>()
              .having((f) => f.step, 'operation', PinStep.relock)
              .having((f) => f.cause, 'cause', cause)
              .having((f) => f.toString(), 'redacted diagnostic', code),
        ),
      );
      expect(stopped, before + 1);
      store.relockError = null;
      access.relock();
      expect(access.access(a), Access.locked);
    }
  });

  test(
    'account authorization shares throttling and never unlocks a group',
    () async {
      expect(await policy.authorizeAccount(''), Decision.accepted);
      store.synthetic = '1234';
      store.protected.add(a);
      expect(await policy.authorizeAccount(''), Decision.invalid);
      expect(await policy.authorizeAccount('1234'), Decision.accepted);
      expect(store.grants, isEmpty);
      for (var i = 0; i < 2; i++) {
        expect(await policy.authorizeAccount('1111'), Decision.incorrect);
      }
      expect(await policy.submit(open, current: '1111'), Decision.throttled);
      expect(await policy.authorizeAccount('1234'), Decision.throttled);
      expect(store.grants, isEmpty);
    },
  );

  test(
    'pending PIN and verified edit expire on background or relock',
    () async {
      store.synthetic = '1234';
      final guard = policy.accountGuard();
      final verification = store.delayed = Completer<bool>();
      final attempt = policy.authorizeAccount('1234');
      await Future<void>.delayed(Duration.zero);
      expect(await policy.submit(open, current: '1234'), Decision.cancelled);
      policy.background(policy.relock);
      verification.complete(true);
      expect(await attempt, Decision.cancelled);
      policy.resume();
      expect(guard(), isFalse);
      final second = policy.accountGuard();
      policy.relock();
      expect(second(), isFalse);
    },
  );

  test('backgrounding while deriving a replacement preserves the existing verifier', () async {
    store.synthetic = '1234';
    final ready = store.ready = Completer<void>();
    final result = policy.submit(
      change,
      current: '1234',
      next: '5678',
      confirmation: '5678',
    );
    await store.deriving.future;
    policy.background(policy.relock);
    ready.complete();
    expect(await result, Decision.cancelled);
    expect(store.synthetic, '1234');
  });
  test(
    'setup, change, removal and unlock all enforce their challenges',
    () async {
      expect(
        await policy.submit(setup, next: '1234', confirmation: '1235'),
        Decision.mismatch,
      );
      expect(
        await policy.submit(setup, next: '1234', confirmation: '1234'),
        Decision.accepted,
      );
      expect(
        await policy.submit(setup, next: '3333', confirmation: '3333'),
        Decision.unavailable,
      );
      for (final group in [a, b]) {
        final protect = (action: Action.protect, group: group);
        expect(
          await policy.submit(protect, current: '1111'),
          Decision.incorrect,
        );
        expect(
          await policy.submit(protect, current: '1234'),
          Decision.accepted,
        );
      }
      expect(await policy.submit(open, current: '1234'), Decision.accepted);
      expect(policy.mayOpen(a, [a]), isTrue);
      expect(policy.mayOpen(a, [a, b]), isFalse);
      expect(
        await policy.submit(
          change,
          current: '3333',
          next: '0000',
          confirmation: '0000',
        ),
        Decision.incorrect,
      );
      expect(
        await policy.submit(
          change,
          current: '1234',
          next: '0000',
          confirmation: '0000',
        ),
        Decision.accepted,
      );
      expect(policy.mayOpen(a, [a]), isFalse);
      const remove = (action: Action.remove, group: a);
      expect(await policy.submit(remove, current: '1234'), Decision.incorrect);
      expect(await policy.submit(remove, current: '0000'), Decision.accepted);
      expect(policy.access(a), Access.unprotected);
      expect(policy.access(b), Access.locked);
    },
  );
  test('throttling survives relaunch and applies across challenges', () async {
    store.synthetic = '0456';
    store.protected.add(a);
    for (var i = 0; i < 3; i++) {
      expect(
        await policy.submit(open, current: '9999'),
        i == 2 ? Decision.throttled : Decision.incorrect,
      );
    }
    policy.close();
    policy = session();
    expect(
      await policy.submit(
        change,
        current: '0456',
        next: '0000',
        confirmation: '0000',
      ),
      Decision.throttled,
    );
    now = now.add(const Duration(seconds: 30));
    expect(await policy.submit(open, current: '0456'), Decision.accepted);
    expect(store.attempts.failures, 0);
  });
  test(
    'continuous background expiry and no stale or concurrent unlock',
    () async {
      store.synthetic = '0000';
      store.protected.add(a);
      await policy.submit(open, current: '0000');
      policy.background(policy.relock);
      now = now.add(const Duration(minutes: 4));
      expect(policy.resume(), isFalse);
      expect(policy.mayOpen(a, [a]), isTrue);
      policy.background(policy.relock);
      now = now.add(const Duration(minutes: 4));
      policy.background(policy.relock);
      now = now.add(const Duration(minutes: 1));
      if (policy.resume()) policy.relock();
      expect(policy.access(a), Access.locked);
      final delayed = store.delayed = Completer<bool>();
      final pending = policy.submit(open, current: '0000');
      expect(await policy.submit(open, current: '0000'), Decision.cancelled);
      policy.relock();
      delayed.complete(true);
      expect(await pending, Decision.cancelled);
      expect(policy.access(a), Access.locked);
    },
  );
}
