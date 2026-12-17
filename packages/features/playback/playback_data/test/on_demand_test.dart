import 'dart:async';

import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:network_core/network_core.dart';
import 'package:player_testing/player_testing.dart';
import 'package:test/test.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

void main() {
  for (final format in ['mp4', 'mkv']) {
    test(
      'movie session plays $format, rejects access changes and stops on relock',
      () async {
        final db = MemoryDatabase();
        addTearDown(db.close);
        final vault = FakeVaultStore().open(VaultAccount.generate());
        addTearDown(vault.close);
        await vault.replace(
          ProviderCredentials(
            'https://example.invalid',
            'synthetic-user',
            'synthetic-password',
          ),
        );
        db.beginSection(LibraryKind.movies)
          ..stage([
            GroupRow('a', 'Films'),
            ListingRow('42', 'Same', groups: ['a'], format: format),
          ])
          ..commit();
        final driver = ScriptedPlayer();
        addTearDown(driver.dispose);
        final session = XtreamMovieSession(driver, db, vault, OriginPolicy());
        addTearDown(session.stop);
        final item = MovieTarget('42', 'Same', format: format);
        expect(
          (await session.play(item, () => false).single).phase,
          MoviePhase.denied,
        );
        expect(driver.commands, isEmpty);
        final playing = Completer<void>();
        final events = session.play(item, () => true).map((event) {
          if (event.phase == MoviePhase.playing && !playing.isCompleted)
            playing.complete();
          return event;
        }).toList();
        await playing.future;
        session.pause(true);
        session.seek(const Duration(seconds: 4));
        await Future<void>.delayed(Duration.zero);
        db.setProtected(LibraryKey(LibraryKind.movies, 'a'), enabled: true);
        final result = await events;
        expect(result.last.phase, MoviePhase.denied);
        expect(
          result.where(
            (event) =>
                event.phase == MoviePhase.paused &&
                event.position.inSeconds == 4,
          ),
          isNotEmpty,
        );
        expect(driver.commands, ['open', 'stop']);
        expect(
          (await session.play(item, () => true).single).phase,
          MoviePhase.denied,
        );
        expect(driver.commands, ['open', 'stop']);
      },
    );
  }
}
