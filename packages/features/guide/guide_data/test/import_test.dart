import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:guide_data/guide_data.dart';
import 'package:guide_domain/guide_domain.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

const row =
    '<programme channel="a" start="20261025013000 +0100" stop="20261025013000 +0000"><title>Été &amp; Fall</title></programme>';
const feed =
    '<?xml version="1.0"?><!DOCTYPE tv SYSTEM "xmltv.dtd"><tv><channel id="a"/>$row</tv>';

final class _BrokenWriter implements LocalDatabase, BatchLoad<GuideEntry> {
  _BrokenWriter(this.error, {required this.commit});
  final Object error;
  final bool commit;
  @override
  BatchLoad<GuideEntry> beginGuideLoad(GuideSource source) => this;
  @override
  Future<void> add(List<GuideEntry> rows) async {
    if (!commit) throw error;
  }

  @override
  Future<void> finish({DateTime? success}) async => throw error;
  @override
  void rollback() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => throw error;
}

void main() {
  final start = DateTime.utc(2026, 10, 25, 0, 30);
  final end = start.add(const Duration(hours: 1));
  late MemoryDatabase db;
  late CredentialVault vault;
  setUp(() async {
    db = MemoryDatabase();
    addTearDown(db.close);
    db.beginSection(LibraryKind.live)
      ..stage([
        ListingRow('1', 'News', guideId: 'a'),
        ListingRow('2', 'Not found', guideId: 'A'),
        ListingRow('3', 'Unmapped'),
      ])
      ..commit();
    vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials(
        'https://example.invalid/base',
        'synthetic-user',
        'synthetic-password',
      ),
    );
  });
  ProviderGuide setup(Stream<List<int>> bytes, {int status = 200}) {
    final network = ScopedNetworkClient(
      FakeNetworkTransport((request, _) {
        expect(request.uri.path, '/base/xmltv.php');
        expect(
          request.uri.queryParameters.keys,
          unorderedEquals(['username', 'password']),
        );
        return NetworkResponse(status, NetworkHeaders({}), bytes);
      }),
      OriginPolicy(),
      NetworkLimits(maxRetries: 0),
    );
    addTearDown(network.close);
    return ProviderGuide(db, network, vault, now: () => start);
  }

  ProviderGuide failing(
    FakeNetworkTransport transport, {
    LocalDatabase? database,
  }) {
    final network = ScopedNetworkClient(
      transport,
      OriginPolicy(),
      NetworkLimits(),
    );
    addTearDown(network.close);
    return ProviderGuide(database ?? db, network, vault, now: () => start);
  }

  test('actual unmapped channel has no warning and no network traffic', () {
    final transport = FakeNetworkTransport(
      (_, _) => throw StateError('unexpected'),
    );
    final guide = failing(transport);
    expect(guide.read('3', start, end), isEmpty);
    expect(transport.requests, 0);
  });

  test(
    'overlapping refresh callers share the publication and result',
    () async {
      final transport = FakeNetworkTransport(
        (_, _) => NetworkResponse(
          200,
          NetworkHeaders({}),
          Stream.value(utf8.encode(feed)),
        ),
      );
      final guide = failing(transport);
      await Future.wait([guide.refresh(), guide.refresh()]);
      expect(transport.requests, 1);
      expect(guide.lastSuccess, start);
    },
  );

  test('a simultaneous extra guide load is busy before any request', () async {
    final transport = FakeNetworkTransport(
      (_, _) => throw StateError('unexpected'),
    );
    final guide = failing(transport);
    final other = db.beginGuide(GuideSource.extra);
    await expectLater(guide.refresh(), throwsA(GuideFailure.stageBusy));
    expect(transport.requests, 0);
    other.rollback();
  });

  for (final (cause, staging, commit) in [
    (DatabaseFailure.busy, GuideFailure.stageBusy, GuideFailure.commitBusy),
    (GuideWriteFailure.full, GuideFailure.stageFull, GuideFailure.commitFull),
    (DatabaseFailure.storage, GuideFailure.stage, GuideFailure.commit),
    (
      StateError('https://marker.invalid/private?token=secret'),
      GuideFailure.stage,
      GuideFailure.commit,
    ),
  ]) {
    test(
      'writer distinguishes preparation and commit for ${cause.runtimeType} $staging',
      () async {
        for (final atCommit in [true, false]) {
          final guide = failing(
            FakeNetworkTransport(
              (_, _) => NetworkResponse(
                200,
                NetworkHeaders({}),
                Stream.value(utf8.encode(feed)),
              ),
            ),
            database: _BrokenWriter(cause, commit: atCommit),
          );
          await expectLater(
            guide.refresh(),
            throwsA(atCommit ? commit : staging),
          );
          expect(
            () => guide.lastSuccess,
            throwsA(
              cause == DatabaseFailure.busy
                  ? GuideFailure.readBusy
                  : GuideFailure.read,
            ),
          );
        }
      },
    );
  }

  for (final (status, error) in [
    (401, GuideFailure.denied),
    (403, GuideFailure.denied),
    (408, GuideFailure.timeout),
    (404, GuideFailure.response),
    (503, GuideFailure.outage),
    (429, GuideFailure.limited),
  ]) {
    test('$status reaches guide without nested transport retries', () async {
      final transport = FakeNetworkTransport(
        (_, _) =>
            NetworkResponse(status, NetworkHeaders({}), const Stream.empty()),
      );
      await expectLater(failing(transport).refresh(), throwsA(error));
      expect(transport.requests, 1);
    });
  }

  for (final (error, expected) in [
    (NetworkFailure.timeout, GuideFailure.timeout),
    (NetworkFailure.refused, GuideFailure.refused),
    (NetworkFailure.tls, GuideFailure.tls),
    (NetworkFailure.cancelled, GuideFailure.cancelled),
    (NetworkFailure.closed, GuideFailure.serviceClosed),
    (NetworkFailure.interrupted, GuideFailure.interrupted),
    (NetworkFailure.invalidResponse, GuideFailure.response),
  ]) {
    test('$error maps without redispatch or credential diagnostics', () async {
      final transport = FakeNetworkTransport((_, _) => throw error);
      await expectLater(failing(transport).refresh(), throwsA(expected));
      expect(transport.requests, 1);
    });
  }

  test(
    'closed login vault is distinct from a closed guide connection',
    () async {
      vault.close();
      final transport = FakeNetworkTransport(
        (_, _) => throw StateError('unexpected request'),
      );
      await expectLater(
        failing(transport).refresh(),
        throwsA(GuideFailure.loginClosed),
      );
      expect(transport.requests, 0);
    },
  );

  test('a busy settings read keeps its cause in the correction and current channels', () {
    final transport = FakeNetworkTransport(
      (_, _) => throw StateError('unexpected request'),
    );
    final guide = failing(
      transport,
      database: _BrokenWriter(DatabaseFailure.busy, commit: false),
    );
    expect(() => guide.settings('1'), throwsA(GuideFailure.readBusy));
    expect(() => guide.read('1', start, end), throwsA(GuideFailure.readBusy));
    expect(transport.requests, 0);
  });

  for (final scenario in [
    'success',
    'cancellation',
    'replaced login',
    'closed',
    'redirect limit',
    'refusal',
  ]) {
    test(
      'deferred redirect goes directly to the validated hop: $scenario',
      () async {
        var now = start;
        final paths = <String>[];
        final transport = FakeNetworkTransport((request, _) {
          paths.add(request.uri.path);
          if (request.uri.path == '/base/xmltv.php' ||
              scenario == 'redirect limit' ||
              scenario == 'refusal') {
            return NetworkResponse(
              302,
              NetworkHeaders({
                'Location': [
                  scenario == 'refusal' && paths.length > 1
                      ? 'https://other.invalid/no'
                      : '/next',
                ],
                'Retry-After': ['120'],
              }),
              const Stream.empty(),
            );
          }
          expect(request.uri.query, isEmpty);
          return NetworkResponse(
            200,
            NetworkHeaders({}),
            Stream.value(utf8.encode(feed)),
          );
        });
        final network = ScopedNetworkClient(
          transport,
          OriginPolicy(),
          NetworkLimits(maxRedirects: scenario == 'redirect limit' ? 1 : 3),
        );
        addTearDown(network.close);
        final guide = ProviderGuide(db, network, vault, now: () => now);
        await expectLater(guide.refresh(), throwsA(isA<GuideRetryAfter>()));
        now = now.add(const Duration(seconds: 119));
        await expectLater(guide.refresh(), throwsA(isA<GuideRetryAfter>()));
        expect(paths, ['/base/xmltv.php']);
        now = now.add(const Duration(seconds: 1));
        if (scenario == 'cancellation') guide.cancel();
        if (scenario == 'closed') network.close();
        if (scenario == 'replaced login') {
          await vault.replace(
            ProviderCredentials(
              'https://example.invalid/base',
              'new-user',
              'new-password',
            ),
          );
        }
        if (scenario == 'success') {
          await guide.refresh();
          expect(guide.lastSuccess, now);
          expect(guide.read('1', start, end).single.title, 'Été & Fall');
        } else {
          final failure = switch (scenario) {
            'cancellation' => GuideFailure.cancelled,
            'closed' => GuideFailure.serviceClosed,
            _ => GuideFailure.refused,
          };
          await expectLater(guide.refresh(), throwsA(failure));
          expect(guide.lastSuccess, isNull);
        }
        expect(paths, [
          '/base/xmltv.php',
          if (['success', 'redirect limit', 'refusal'].contains(scenario))
            '/next',
        ]);
      },
    );
  }

  for (final allowed in [true, false]) {
    test(
      'redirect delay never dispatches early or overrides refusal, allowed=$allowed',
      () async {
        final transport = FakeNetworkTransport(
          (_, _) => NetworkResponse(
            302,
            NetworkHeaders({
              'Location': [allowed ? '/next' : 'https://other.invalid/next'],
              'Retry-After': ['120'],
            }),
            const Stream.empty(),
          ),
        );
        await expectLater(
          failing(transport).refresh(),
          throwsA(
            allowed
                ? isA<GuideRetryAfter>()
                      .having(
                        (v) => v.failure,
                        'cause',
                        GuideFailure.redirectWait,
                      )
                      .having(
                        (v) => v.until,
                        'deadline',
                        start.add(const Duration(minutes: 2)),
                      )
                : GuideFailure.refused,
          ),
        );
        expect(transport.requests, 1);
      },
    );
  }

  for (final value in ['3600', HttpDate.format(end)]) {
    test(
      'Retry-After survives a checked redirect and reaches the scheduler ($value)',
      () async {
        final transport = FakeNetworkTransport((request, count) {
          expect(request.allowRetries, isFalse);
          return count == 1
              ? NetworkResponse(
                  302,
                  NetworkHeaders({
                    'Location': ['/next'],
                  }),
                  const Stream.empty(),
                )
              : NetworkResponse(
                  503,
                  NetworkHeaders({
                    'Retry-After': [value],
                  }),
                  const Stream.empty(),
                );
        });
        await expectLater(
          failing(transport).refresh(),
          throwsA(
            isA<GuideRetryAfter>()
                .having((v) => v.failure, 'cause', GuideFailure.outage)
                .having((v) => v.until, 'minimum', end),
          ),
        );
        expect(transport.requests, 2);
      },
    );
  }

  for (final text in [
    'Local landscapes',
    'token=unsafe',
    'https://example.invalid',
    'synthetic-password',
    'x' * 1025,
    '',
  ]) {
    test('description policy case ${text.length}', () async {
      final guide = setup(
        Stream.value(
          utf8.encode(
            feed.replaceFirst(
              '</programme>',
              '<desc><![CDATA[$text]]></desc></programme>',
            ),
          ),
        ),
      );
      await guide.refresh();
      final p = guide.read('1', start, end).single;
      expect(p.title, 'Été & Fall');
      expect(p.description, text == 'Local landscapes' ? text : null);
    });
  }

  test('manual selection, converted timestamp and combined offset across midnight', () async {
    final guide = setup(
      Stream.value(
        utf8.encode(
          '<tv><channel id="a"><display-name>Local East</display-name></channel><channel id="other"><display-name>token=unsafe</display-name></channel>$row</tv>',
        ),
      ),
    );
    await guide.refresh();
    expect(db.findStations('other', 0).single.name, isNull);
    final instant = DateTime.utc(2026, 10, 24, 23, 30);
    db.beginGuide(GuideSource.extra)
      ..stage([
        GuideStation('b', 'Local West'),
        GuideInterval(
          'b',
          instant,
          instant.add(const Duration(minutes: 30)),
          'West',
          description: 'Late bulletin',
        ),
      ])
      ..commit(instant);
    expect(
      guide.search('1', 'local', 0, instant).map((m) => m.name),
      unorderedEquals(['Local East', 'Local West']),
    );
    const station = (feed: ScheduleFeed.extra, id: 'b');
    guide.save('1', station, 0, 60, -15);
    final day = DateTime.utc(2026, 10, 25);
    final stop = day.add(const Duration(hours: 1));
    final projected = guide.read('1', day, stop);
    final slot = scheduleSlots(day, stop, projected)[1];
    expect(slot.show!.title, 'West');
    expect(slot.show!.description, 'Late bulletin');
    expect(
      guide.search('1', 'West', 0, day).single.programme!.description,
      'Late bulletin',
    );
    expect(slot.from, day.add(const Duration(minutes: 15)));
    expect(slot.until, day.add(const Duration(minutes: 45)));
    expect(
      guide
          .read('1', slot.from, slot.from.add(const Duration(seconds: 1)))
          .single
          .start,
      slot.from,
    );
    expect(guide.read('1', slot.until, stop), isEmpty);
    db.beginGuide(GuideSource.extra)
      ..stage([
        GuideStation('c', 'Replacement'),
        GuideInterval('c', start, end, 'Replacement programme'),
      ])
      ..commit(day);
    expect(guide.settings('1').missing, isTrue);
    expect(guide.settings('1').manual, station);
    expect(guide.read('1', start, end), isEmpty);
    db.removeExtraGuide();
    expect(guide.settings('1').missing, isFalse);
    expect(guide.settings('1').manual, isNull);
    expect(guide.settings('1').selected, (
      feed: ScheduleFeed.provider,
      id: 'a',
    ));
    expect(
      guide.read('1', start, end).single.start,
      start.subtract(const Duration(minutes: 15)),
    );
    guide.save('1', null, 0, 0, 0);
    expect(guide.read('1', start, end).single.start, start);
  });

  test(
    'preview picks the latest overlapping programme just like the timeline',
    () {
      final guide = setup(const Stream.empty());
      final at = start.add(const Duration(minutes: 30));
      db.beginGuide(GuideSource.provider)
        ..stage([
          GuideStation('a', 'Local'),
          GuideInterval('a', start, end, 'Long programme'),
          GuideInterval(
            'a',
            at,
            at.add(const Duration(minutes: 10)),
            'Short bulletin',
          ),
        ])
        ..commit(start);
      final preview = guide
          .search('1', 'Local', 0, at.toLocal())
          .single
          .programme!;
      final grid = scheduleSlots(at, end, guide.read('1', at, end));
      expect(preview.title, 'Short bulletin');
      expect(preview.title, grid.first.show!.title);
      expect(preview.start, grid.first.show!.start);
      expect(
        guide
            .search('1', 'Local', 0, start.subtract(const Duration(minutes: 5)))
            .single
            .programme!
            .title,
        'Long programme',
      );
    },
  );

  for (final compressed in [false, true]) {
    test(
      'split bytes, exact IDs and repeated autumn hour, gzip=$compressed',
      () async {
        final raw = utf8.encode(feed);
        final bytes = compressed ? gzip.encode(raw) : raw;
        final guide = setup(Stream.fromIterable(bytes.map((b) => [b])));
        await guide.refresh();
        expect(guide.lastSuccess, start);
        final programme = guide.read('1', start, end).single;
        expect(
          [programme.start, programme.stop, programme.title],
          [start, end, 'Été & Fall'],
        );
        expect(guide.read('2', start, end), isEmpty);
        expect(
          guide.read('1', end, end.add(const Duration(hours: 1))),
          isEmpty,
        );
      },
    );
  }
  test(
    'truncated batch, malformed dates, empty and ambiguous replacements',
    () async {
      ProviderGuide xml(String text) => setup(Stream.value(utf8.encode(text)));
      await xml(feed).refresh();
      for (final broken in [
        '',
        'x',
        '<tv/>',
        '<error/>',
        feed.replaceFirst('id="a"', 'id="/watch?sig=marker"'),
        feed.replaceFirst('20261025', '20260230'),
        feed.replaceFirst('</tv>', row * 300),
        feed.replaceFirst('</title>', '</other>'),
      ]) {
        final next = xml(broken);
        await expectLater(
          next.refresh(),
          throwsA(
            broken.contains('20260230')
                ? GuideFailure.timestamp
                : GuideFailure.invalid,
          ),
        );
        expect(next.read('1', start, end).single.title, 'Été & Fall');
        expect(next.lastSuccess, start);
      }
      final duplicate = xml(feed.replaceFirst(row, '<channel id="a"/>$row'));
      await duplicate.refresh();
      expect(duplicate.read('1', start, end), isEmpty);
    },
  );
  test('select one translation and never display blank, unsafe or oversized labels', () async {
    for (final text in [
      '',
      'x' * 1025,
      'prefix %73ynthetic-user',
      'https://example.invalid/private',
      '/watch?sig=marker',
      'token = marker',
    ]) {
      final guide = setup(
        Stream.value(utf8.encode(feed.replaceFirst('Été &amp; Fall', text))),
      );
      await guide.refresh();
      expect(guide.read('1', start, end).single.title, 'Programme');
    }
    final translated = setup(
      Stream.value(
        utf8.encode(
          feed.replaceFirst('</title>', '</title><title>Other</title>'),
        ),
      ),
    );
    await translated.refresh();
    expect(translated.read('1', start, end).single.title, 'Été & Fall');
  });
  test('ignore a blank translation and preserve CDATA', () async {
    final xml = feed.replaceFirst(
      'Été &amp; Fall',
      '   </title><title>Local <![CDATA[News]]>',
    );
    final guide = setup(Stream.value(utf8.encode(xml)));
    await guide.refresh();
    expect(guide.read('1', start, end).single.title, 'Local News');
  });
  test('unassignable station IDs cannot poison or contaminate a safe schedule', () async {
    for (final bad in ['', 'x' * 513, '/watch?sig=marker', 'synthetic-user']) {
      final mixed = feed.replaceFirst(
        row,
        '<channel id="$bad"/>$row${row.replaceFirst('channel="a"', 'channel="$bad"')}',
      );
      final guide = setup(Stream.value(utf8.encode(mixed)));
      await guide.refresh();
      expect(guide.read('1', start, end), hasLength(1));
      expect(
        db.programmes(GuideWindow(GuideSource.provider, bad, start, end)),
        isEmpty,
      );
    }
  });
  test('reject a replacement with no usable spans and keep only positive intervals in a mixed feed', () async {
    final bad = row.replaceFirst('+0000', '+0100');
    final mixed = setup(
      Stream.value(utf8.encode(feed.replaceFirst(row, '$bad$row'))),
    );
    await mixed.refresh();
    expect(mixed.read('1', start, end), hasLength(1));
    final empty = setup(Stream.value(utf8.encode(feed.replaceFirst(row, bad))));
    await expectLater(empty.refresh(), throwsA(GuideFailure.invalid));
    expect(empty.read('1', start, end), hasLength(1));
  });
  test('refusal and transport failure keep last good records', () async {
    await setup(Stream.value(utf8.encode(feed))).refresh();
    final blocked = setup(const Stream.empty(), status: 403);
    await expectLater(blocked.refresh(), throwsA(GuideFailure.denied));
    final offline = setup(Stream.error(NetworkFailure.offline));
    await expectLater(offline.refresh(), throwsA(GuideFailure.unavailable));
    expect(offline.read('1', start, end), hasLength(1));
  });
  test('cancellation can never publish a partial batch', () async {
    final controller = StreamController<List<int>>();
    final guide = setup(controller.stream);
    final work = guide.refresh();
    await Future<void>.delayed(Duration.zero);
    controller.add(utf8.encode(feed.replaceFirst('</tv>', row * 300)));
    await Future<void>.delayed(Duration.zero);
    guide.cancel();
    controller.close();
    await expectLater(work, throwsA(GuideFailure.cancelled));
    expect(guide.lastSuccess, isNull);
  });
}
