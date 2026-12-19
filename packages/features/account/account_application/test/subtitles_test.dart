import 'dart:async';

import 'package:account_application/subtitles.dart';
import 'package:account_domain/account_domain.dart';
import 'package:account_domain/subtitles.dart';
import 'package:test/test.dart';

final class _Account implements SubtitleAccount {
  @override
  bool configured = true;
  int saves = 0, removals = 0;
  final auth = Completer<void>(), write = Completer<void>();
  final now = DateTime.utc(2030);
  @override
  Future<DateTime?> expiry() =>
      inspect?.call() ?? (throw StateError('synthetic-marker'));
  Future<DateTime?> Function()? inspect;
  @override
  Future<DateTime> connect(
    SubtitleLogin login,
    void Function() committing, {
    required void Function() checkCurrent,
  }) async {
    await auth.future;
    checkCurrent();
    committing();
    saves++;
    await write.future;
    return now;
  }

  @override
  Future<void> disconnect([void Function()? committing]) async {
    committing?.call();
    removals++;
    await write.future;
  }

  @override
  void cancel() {}
}

void main() {
  late _Account source;
  late ManageSubtitleAccount useCase;
  bool active = true;
  int checks = 0;
  EditError? issue;
  setUp(() {
    source = _Account();
    useCase = ManageSubtitleAccount(source, () => source.now);
    active = true;
    checks = 0;
    issue = null;
  });
  Future<DateTime?> change({bool remove = false}) => useCase.change(
    login: remove ? null : const SubtitleLogin('demo', 'synthetic'),
    authorize: () async {
      checks++;
      return issue;
    },
    current: () => active,
    committing: () {},
  );
  Matcher diagnostic(String code) =>
      throwsA(isA<SubtitleFailure>().having((e) => e.code, 'code', code));

  test('inspection retires only current, unavailable grants without a vault mutation', () async {
    final changes = <bool>[];
    useCase = ManageSubtitleAccount(
      source,
      () => source.now,
      onCommit: changes.add,
    );
    final late = Completer<DateTime?>();
    source.inspect = () => late.future;
    final pending = useCase.inspect();
    useCase.cancel();
    late.complete(null);
    await expectLater(pending, diagnostic('OS103'));
    source.inspect = () async => source.now.add(const Duration(minutes: 1));
    expect(await useCase.inspect(), isNotNull);
    expect(changes, isEmpty);
    source.inspect = () async => null;
    expect(await useCase.inspect(), isNull);
    source.inspect = () async => source.now;
    expect(await useCase.inspect(), source.now);
    source.inspect = () async =>
        throw const SubtitleFailure(SubtitleStep.inspect, SubtitleCause.denied);
    await expectLater(useCase.inspect(), diagnostic('OS122'));
    expect(changes, [true, false, true, false, true, false]);
    expect(source.saves, 0);
    expect(source.removals, 0);
  });

  test('no PIN or sign-in attempt without a configured service', () async {
    source.configured = false;
    await expectLater(change(), diagnostic('OS301'));
    expect(checks, 0);
    issue = EditIssue.throttled;
    await expectLater(change(remove: true), throwsA(issue));
    expect(source.removals, 0);
  });

  test('relock retires an authenticated attempt before dispatch', () async {
    final attempt = change();
    await Future<void>.value();
    active = false;
    source.auth.complete();
    await expectLater(attempt, diagnostic('OS203'));
    expect(source.saves, 0);
    expect(useCase.pending, isNull);
  });

  test(
    'reset waits for an accepted write, never grants another change',
    () async {
      final attempt = change();
      source.auth.complete();
      await Future<void>.delayed(Duration.zero);
      expect(source.saves, 1);
      await expectLater(change(remove: true), diagnostic('OS204'));
      useCase.close();
      final drain = useCase.pending!;
      await expectLater(change(remove: true), diagnostic('OS203'));
      source.write.complete();
      expect(await attempt, source.now);
      await drain;
      expect(source.removals, 0);
      expect(useCase.pending, isNull);
    },
  );

  test(
    'synchronous exceptions cannot expose data or strand the scope',
    () async {
      await expectLater(useCase.inspect(), diagnostic('OS199'));
      expect(useCase.pending, isNull);
      source.write.complete();
      expect(await change(remove: true), isNull);
      expect(source.removals, 1);
    },
  );
}
