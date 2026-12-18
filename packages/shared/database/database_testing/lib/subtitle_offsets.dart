part of 'database_testing.dart';

void _subtitleOffsetContract(LocalDatabase Function() open) {
  test(
    'subtitle offsets follow exact items and tracks through refresh and reset',
    () {
      final db = open();
      addTearDown(db.close);
      void publish() {
        for (final kind in [LibraryKind.movies, LibraryKind.series]) {
          db.beginSection(kind)
            ..stage([
              GroupRow('g', 'Group'),
              ListingRow('1', 'Same', groups: ['g']),
              ListingRow('2', 'Same'),
            ])
            ..commit();
        }
        for (final id in ['1', '2']) {
          db.cacheEpisodes(id, 'Same', [
            EpisodeRow('1', 'Part'),
            EpisodeRow('2', 'Part'),
          ]);
        }
      }

      publish();
      final offsets = db.subtitleOffsets;
      final movie = (item: ProgressKey.movie('1'), fingerprint: 'a' * 64);
      final episode = (
        item: ProgressKey.episode('1', '1'),
        fingerprint: movie.fingerprint,
      );
      final other = (item: movie.item, fingerprint: 'b' * 64);
      const early = Duration(milliseconds: -300),
          late = Duration(milliseconds: 500);
      expect(offsets.save(movie, early), isTrue);
      expect(offsets.save(episode, late), isTrue);
      expect(offsets.save(other, late), isTrue);
      publish();
      for (final item in [
        ProgressKey.movie('2'),
        ProgressKey.episode('1', '2'),
        ProgressKey.episode('2', '1'),
      ]) {
        expect(
          offsets.read((item: item, fingerprint: movie.fingerprint)),
          Duration.zero,
        );
      }
      final group = LibraryKey(LibraryKind.movies, 'g');
      db.setProtected(group, enabled: true);
      expect(offsets.read(movie), isNull);
      expect(offsets.save(movie, Duration.zero), isFalse);
      db.unlockGroup(group);
      expect(offsets.read(movie), early);
      expect(offsets.save(movie, Duration.zero), isTrue);
      expect(offsets.read(movie), Duration.zero);
      expect(offsets.read(episode), late);
      expect(offsets.read(other), late);
      for (final bad in ['private-fixture', 'x' * 64, '0' * 65]) {
        expect(
          () => offsets.save((item: movie.item, fingerprint: bad), late),
          throwsA(DatabaseFailure.invalid),
        );
      }
      for (final bad in [
        const Duration(seconds: 31),
        const Duration(microseconds: 1),
      ]) {
        expect(
          () => offsets.save(episode, bad),
          throwsA(DatabaseFailure.invalid),
        );
      }
      db.markResetPending();
      expect(offsets.read(episode), isNull);
      expect(offsets.save(other, early), isFalse);
      db.reset();
      publish();
      expect(offsets.read(episode), Duration.zero);
      expect(offsets.read(other), Duration.zero);
      db.close();
      expect(() => offsets.read(movie), throwsA(DatabaseFailure.closed));
    },
  );
}
