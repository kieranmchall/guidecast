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
  test(
    'renderer errors terminate live playback without requesting another format',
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
      player.interrupt(PlayerFailure.videoSurface);
      expect(await stream.moveNext(), isTrue);
      expect(stream.current, LiveEvent.failed);
      expect(transport.videoProblem?.code, 'VIDEO-SURFACE');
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
