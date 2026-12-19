import 'dart:async';

import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:player_core/player_core.dart';
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final class _Delayed extends SessionPlayer {
  final resolutions = <Completer<void>>[];
  final opened = <MediaSource>[];
  late Tune current;
  UnsupportedMedia? reject;
  @override
  Future<int> open(MediaKind kind, ResolveSource resolve) {
    final gate = Completer<void>();
    resolutions.add(gate);
    return super.open(kind, (tune) async {
      final source = await resolve(tune);
      await gate.future;
      return source;
    });
  }

  @override
  void load(Tune tune, MediaSource source) {
    current = tune;
    if (reject case final detail?) {
      this.fail(tune, PlayerFailure.unsupported, unsupported: detail);
      return;
    }
    opened.add(source);
    publish(PhaseChanged(tune.generation, PlaybackPhase.playing));
  }

  @override
  void release() {}
  @override
  void setPaused(bool paused) {}
  @override
  void setPosition(Duration position) {}
  @override
  void setTrack(TrackKind kind, int? id) {}
}

void main() {
  late CredentialVault vault;
  late MemoryDatabase db;
  final base = Uri.parse('http://localhost:6789/base');
  final policy = OriginPolicy(consentedHttp: [base]);
  setUp(() async {
    db = MemoryDatabase();
    addTearDown(db.close);
    db.beginSection(LibraryKind.live)
      ..stage([
        for (final id in ['1', '2', '3', '7', '8'])
          ListingRow(id, 'Channel $id'),
      ])
      ..commit();
    vault = FakeVaultStore().open(VaultAccount.generate());
    addTearDown(vault.close);
    await vault.replace(
      ProviderCredentials(base.toString(), 'user+', 'secret? &#'),
    );
  });
  test('retain the first local denial during source resolution', () async {
    final player = ScriptedPlayer();
    addTearDown(player.dispose);
    final transport = XtreamLive(player, vault, policy, db);
    addTearDown(transport.stop);
    for (final (cause, code) in [
      (DatabaseFailure.invalid, 'L102'),
      (DatabaseFailure.busy, 'L103'),
      (DatabaseFailure.closed, 'L104'),
      (DatabaseFailure.finished, 'L105'),
      (DatabaseFailure.storage, 'L106'),
      (DatabaseFailure.migration, 'L107'),
      (StateError('private-fixture'), 'L100'),
    ]) {
      var denyOnce = false;
      final channel = LiveChannel.fromSearch(
        '1',
        label: 'Channel 1',
        current: () {
          if (!denyOnce) return true;
          denyOnce = false;
          throw cause;
        },
      );
      final events = transport.start(channel, LiveFormat.hls).toList();
      // The initial read passed. A post-vault failure need not reproduce.
      denyOnce = true;
      expect(await events, [LiveEvent.blocked]);
      expect(transport.restriction(channel), isNull);
      expect(transport.accessFailure?.code, code);
      expect(transport.information, isNull);
      transport.stop();
      expect(transport.accessFailure, isNull);
    }
    expect(player.commands, isEmpty);
  });

  test('a locked shared station cannot start engine resolution', () async {
    const live = LibraryKind.live;
    db.beginSection(live)
      ..stage([
        GroupRow('a', 'First'),
        GroupRow('b', 'Second'),
        ListingRow('1', 'Station', groups: ['a', 'b']),
      ])
      ..commit();
    db.setProtected(LibraryKey(live, 'a'), enabled: true);
    final player = _Delayed();
    addTearDown(player.dispose);
    final transport = XtreamLive(player, vault, policy, db);
    addTearDown(transport.stop);
    for (final format in LiveFormat.values) {
      expect(
        await transport.start(LiveChannel('1'), format).first,
        LiveEvent.blocked,
      );
    }
    expect(player.resolutions, isEmpty);
  });

  for (final action in ['retry', 'refresh', 'relock']) {
    test(
      'unsaving a hidden live tune never grants a new source after $action',
      () async {
        const live = LibraryKind.live;
        final key = LibraryKey(live, '1');
        final group = LibraryKey(live, 'a');
        void publish(String title) {
          db.beginSection(live)
            ..stage([
              GroupRow('a', 'Private group'),
              ListingRow('1', title, groups: ['a']),
            ])
            ..commit();
        }

        publish('Station');
        db.changeGroup(group, GroupChange.hide);
        if (action == 'relock') {
          db.setProtected(group, enabled: true);
          db.unlockGroup(group);
        }
        db.save(key, enabled: true);
        final player = ScriptedPlayer();
        addTearDown(player.dispose);
        final transport = XtreamLive(player, vault, policy, db);
        addTearDown(transport.stop);
        final channel = LiveChannel('1', label: 'Station');
        final events = StreamIterator(
          transport.start(channel, LiveFormat.hls).distinct(),
        );
        addTearDown(events.cancel);
        expect(await events.moveNext(), isTrue);
        expect(events.current, LiveEvent.playing);
        db.save(key, enabled: false);
        await Future<void>.delayed(Duration.zero);
        expect(db.containsListing(key), isFalse);
        expect(transport.restriction(channel), isNull);
        expect(
          transport.restriction(LiveChannel('1', label: 'Station')),
          LiveAccessFailure.unavailable,
        );
        expect(player.commands, ['open']);
        if (action != 'retry') {
          if (action == 'refresh') {
            publish('Renamed');
          } else {
            db.relockGroups();
          }
          expect(await events.moveNext(), isTrue);
          expect(events.current, LiveEvent.blocked);
          expect(player.commands, ['open', 'stop']);
          expect(transport.restriction(channel), LiveAccessFailure.unavailable);
        }
        expect(
          await transport.start(channel, LiveFormat.hls).first,
          LiveEvent.blocked,
        );
        expect(player.commands, ['open', 'stop']);
      },
    );
  }

  test('only a current search result may play a hidden channel and any locked membership revokes it', () async {
    const live = LibraryKind.live;
    final a = LibraryKey(live, 'a'), b = LibraryKey(live, 'b');
    db.beginSection(live)
      ..stage([
        GroupRow('a', 'First'),
        GroupRow('b', 'Second'),
        ListingRow('1', 'Station', groups: ['a', 'b']),
      ])
      ..commit();
    db.changeGroup(a, GroupChange.hide);
    db.changeGroup(b, GroupChange.hide);
    final key = LibraryKey(live, '1');
    expect(db.isSaved(key), isFalse);
    expect(db.containsListing(key), isFalse);
    final player = ScriptedPlayer();
    addTearDown(player.dispose);
    final transport = XtreamLive(player, vault, policy, db);
    addTearDown(transport.stop);
    Future<LiveEvent> first(LiveChannel channel) =>
        transport.start(channel, LiveFormat.hls).first;
    expect(await first(LiveChannel('1', label: 'Station')), LiveEvent.blocked);
    var current = true;
    LiveChannel selected(String label) =>
        LiveChannel.fromSearch('1', label: label, current: () => current);
    expect(await first(selected('Renamed')), LiveEvent.blocked);
    expect(player.commands, isEmpty);
    final stream = StreamIterator(
      transport.start(selected('Station'), LiveFormat.hls).distinct(),
    );
    addTearDown(stream.cancel);
    expect(await stream.moveNext(), isTrue);
    expect(stream.current, LiveEvent.playing);
    expect(player.commands, ['open']);
    db.setProtected(b, enabled: true);
    expect(await stream.moveNext(), isTrue);
    expect(stream.current, LiveEvent.blocked);
    expect(player.commands, ['open', 'stop']);
    expect(await first(selected('Station')), LiveEvent.blocked);
    db.unlockGroup(b);
    current = false;
    expect(await first(selected('Station')), LiveEvent.blocked);
    current = true;
    expect(await first(selected('Station')), LiveEvent.playing);
    db.relockGroups();
    await Future<void>.delayed(Duration.zero);
    expect(player.commands, ['open', 'stop', 'open', 'stop']);
    expect(await first(selected('Station')), LiveEvent.blocked);
    expect(db.isSaved(key), isFalse);
  });

  test(
    'a withdrawn search slot cancels a pending hidden channel before load',
    () async {
      const live = LibraryKind.live;
      final group = LibraryKey(live, 'a');
      db.beginSection(live)
        ..stage([
          GroupRow('a', 'First'),
          ListingRow('1', 'Station', groups: ['a']),
        ])
        ..commit();
      db.changeGroup(group, GroupChange.hide);
      final player = _Delayed();
      addTearDown(player.dispose);
      final transport = XtreamLive(player, vault, policy, db);
      addTearDown(transport.stop);
      var current = true;
      final selection = LiveChannel.fromSearch(
        '1',
        label: 'Station',
        current: () => current,
      );
      final first = transport.start(selection, LiveFormat.hls).first;
      await Future<void>.delayed(Duration.zero);
      current = false;
      db.saveGuideSettings('1', const GuideSettings(channel: 5));
      expect(await first, LiveEvent.blocked);
      player.resolutions.single.complete();
      await Future<void>.delayed(Duration.zero);
      expect(player.opened, isEmpty);
    },
  );

  for (final (reason, code) in [
    (PlayerFailure.videoSurface, 'VIDEO-SURFACE'),
    (PlayerFailure.videoConversion, 'VIDEO-CONVERSION'),
  ])
    test(
      'renderer error $code terminates live playback without requesting another format',
      () async {
        final player = ScriptedPlayer();
        addTearDown(player.dispose);
        final transport = XtreamLive(player, vault, policy, db);
        addTearDown(transport.stop);
        final stream = StreamIterator(
          transport.start(LiveChannel('1'), LiveFormat.hls).distinct(),
        );
        addTearDown(stream.cancel);
        expect(await stream.moveNext(), isTrue);
        expect(stream.current, LiveEvent.playing);
        player.interrupt(reason);
        expect(await stream.moveNext(), isTrue);
        expect(stream.current, LiveEvent.failed);
        expect(transport.videoProblem?.code, code);
        expect(player.commands, ['open', 'stop']);
        transport.stop();
        expect(transport.videoProblem, isNull);
      },
    );

  test(
    'refresh into a restricted group stops playback and blocks every new tune',
    () async {
      final player = ScriptedPlayer();
      addTearDown(player.dispose);
      final transport = XtreamLive(player, vault, policy, db);
      addTearDown(transport.stop);
      const live = LibraryKind.live;
      db.setProtected(LibraryKey(live, 'a'), enabled: true);
      final stream = StreamIterator(
        transport.start(LiveChannel('1'), LiveFormat.hls).distinct(),
      );
      addTearDown(stream.cancel);
      expect(await stream.moveNext(), isTrue);
      expect(stream.current, LiveEvent.playing);
      db.beginSection(live)
        ..stage([ListingRow('1', 'Renamed')])
        ..commit();
      await Future<void>.delayed(Duration.zero);
      expect(player.commands, ['open']);
      db.beginSection(live)
        ..stage([
          GroupRow('a', 'Group'),
          ListingRow('1', 'First', groups: ['a']),
        ])
        ..commit();
      expect(await stream.moveNext(), isTrue);
      expect(stream.current, LiveEvent.blocked);
      expect(player.commands, ['open', 'stop']);
      expect(
        await transport
            .start(LiveChannel('1'), LiveFormat.transportStream)
            .first,
        LiveEvent.blocked,
      );
      expect(player.commands, ['open', 'stop']);
    },
  );
  test(
    'live tracks bind to the visible tune and refresh after a command',
    () async {
      final player = ScriptedPlayer();
      addTearDown(player.dispose);
      final transport = XtreamLive(player, vault, policy, db);
      addTearDown(transport.stop);
      Future<List<PlaybackTrack>> open(String id) async {
        await transport
            .start(LiveChannel(id, label: 'Channel'), LiveFormat.hls)
            .firstWhere((e) => e == LiveEvent.playing);
        await Future<void>.delayed(Duration.zero);
        return transport.information!.tracks!;
      }

      final original = await open('1');
      expect(original.map((e) => e.label), [
        'Audio 1',
        'Audio 2',
        'Subtitles off',
        'Subtitle 1',
      ]);
      expect(transport.selectTrack(original.last), TrackResult.accepted);
      await Future<void>.delayed(Duration.zero);
      expect(transport.information!.tracks!.last.selected, isTrue);
      expect(transport.selectTrack(original[1]), TrackResult.stale);
      final stale = transport.information!.tracks![1];
      final current = await open('2');
      expect(transport.selectTrack(stale), TrackResult.stale);
      expect(transport.selectTrack(current[1]), TrackResult.accepted);
      await Future<void>.delayed(Duration.zero);
      expect(transport.information!.tracks![1].selected, isTrue);
      expect(player.commands, ['open', 'stop', 'open']);
      final offer = transport.information!.tracks!.first;
      db.beginSection(LibraryKind.live)
        ..stage([ListingRow('1', 'Remaining')])
        ..commit();
      expect(transport.selectTrack(offer), TrackResult.denied);
      await Future<void>.delayed(Duration.zero);
      expect(transport.information, isNull);
    },
  );
  test('a late first resolution cannot open after switching', () async {
    final player = _Delayed();
    addTearDown(player.dispose);
    final transport = XtreamLive(player, vault, policy, db);
    addTearDown(transport.stop);
    final stale = transport.start(LiveChannel('1'), LiveFormat.hls).toList();
    await Future<void>.delayed(Duration.zero);
    final current = transport
        .start(LiveChannel('2'), LiveFormat.transportStream)
        .first;
    player.resolutions.last.complete();
    expect(await current, LiveEvent.playing);
    player.resolutions.first.complete();
    await Future<void>.delayed(Duration.zero);
    expect(await stale, isEmpty);
    final media = player.opened.single;
    expect(media.uri.origin, base.origin);
    expect(media.uri.pathSegments, [
      'base',
      'live',
      'user+',
      'secret? &#',
      '2.ts',
    ]);
    expect(media.uri.hasQuery, isFalse);
    expect(media.uri.hasFragment, isFalse);
    expect(media.toString(), isNot(contains('secret')));
  });
  test('scripted engine stalls, resumes and reports denial', () async {
    final player = ScriptedPlayer();
    addTearDown(player.dispose);
    final transport = XtreamLive(player, vault, policy, db);
    addTearDown(transport.stop);
    final events = StreamIterator(
      transport.start(LiveChannel('1'), LiveFormat.hls).distinct(),
    );
    addTearDown(events.cancel);
    Future<void> next(LiveEvent expected) async {
      expect(await events.moveNext(), isTrue);
      expect(events.current, expected);
    }

    await next(LiveEvent.playing);
    player.stall();
    await next(LiveEvent.buffering);
    player.pause(false);
    await next(LiveEvent.playing);
    player.interrupt(PlayerFailure.authentication);
    await next(LiveEvent.rejected);
  });
  test(
    'opening errors and later native failures retain typed details',
    () async {
      final player = _Delayed();
      addTearDown(player.dispose);
      final transport = XtreamLive(player, vault, policy, db);
      addTearDown(transport.stop);
      for (final cause in UnsupportedCause.values) {
        player.reject = UnsupportedMedia(
          StreamFormat.hls,
          UnsupportedOperation.open,
          cause,
        );
        final pending = transport.start(LiveChannel('1'), LiveFormat.hls).first;
        player.resolutions.last.complete();
        expect(await pending, LiveEvent.incompatible);
        expect(transport.incompatibility?.cause.name, cause.name);
        expect(transport.incompatibility?.cause.stage.name, cause.stage.name);
      }
      player.reject = null;
      final stream = StreamIterator(
        transport.start(LiveChannel('2'), LiveFormat.hls).distinct(),
      );
      addTearDown(stream.cancel);
      player.resolutions.last.complete();
      expect(await stream.moveNext(), isTrue);
      expect(stream.current, LiveEvent.playing);
      expect(transport.incompatibility, isNull);
      player.fail(
        player.current,
        PlayerFailure.unsupported,
        unsupported: const UnsupportedMedia(
          StreamFormat.hls,
          UnsupportedOperation.refresh,
          UnsupportedCause.missing,
        ),
      );
      expect(await stream.moveNext(), isTrue);
      expect(stream.current, LiveEvent.incompatible);
      expect(transport.incompatibility?.code, 'H201');
      transport.stop();
      expect(transport.incompatibility, isNull);
    },
  );
  test('refuses unapproved plaintext before dispatch', () async {
    final player = ScriptedPlayer();
    addTearDown(player.dispose);
    final transport = XtreamLive(player, vault, OriginPolicy(), db);
    addTearDown(transport.stop);
    expect(
      await transport.start(LiveChannel('1'), LiveFormat.hls).first,
      LiveEvent.blocked,
    );
    expect(player.commands, isEmpty);
  });
}
