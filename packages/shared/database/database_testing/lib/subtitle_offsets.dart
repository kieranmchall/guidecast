part of 'database_testing.dart';

void _subtitleOffsetContract(LocalDatabase Function() open) {
  test(
    'archive permissions are bounded, revocable and independent of timing',
    () {
      final db = open();
      addTearDown(db.close);
      db.beginSection(LibraryKind.movies)
        ..stage([ListingRow('1', 'Movie')])
        ..commit();
      final store = db.subtitleChoices;
      final item = ProgressKey.movie('1');
      SubtitleKey key(int n) => (item: item, fingerprint: '$n' * 64);
      final digest = 'f' * 64;
      for (var i = 1; i <= 5; i++) {
        final link = (nonce: '$i' * 64, proof: 'e' * 64);
        expect(
          store.save(key(i), SubtitleChoice.file(digest, binding: link)),
          isTrue,
        );
        expect(store.read(key(i))?.binding, link);
      }
      expect(store.read(key(1))?.binding, isNull);
      expect(store.read(key(2))?.binding, isNotNull);
      expect(store.save(key(2), const SubtitleChoice.off()), isTrue);
      expect(store.read(key(2))?.binding, isNull);
      expect(
        () => store.save(
          key(3),
          SubtitleChoice.file(
            digest,
            binding: (nonce: 'private-marker', proof: 'e' * 64),
          ),
        ),
        throwsA(DatabaseFailure.invalid),
      );
      expect(store.archiveSample(), isNotNull);
      store.revokeArchive();
      expect(store.archiveSample(), isNull);
      for (var i = 3; i <= 5; i++) {
        expect(store.read(key(i))?.binding, isNull);
        expect(store.read(key(i))?.digest, digest);
      }
    },
  );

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
      final choices = db.subtitleChoices;
      final file = SubtitleChoice.file('e' * 64);
      expect(choices.read(movie)?.selected, isFalse);
      expect(choices.save(movie, file), isTrue);
      expect(choices.save(episode, const SubtitleChoice.off()), isTrue);
      expect(choices.read(other)?.selected, isFalse);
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
          choices.read((item: item, fingerprint: movie.fingerprint))?.selected,
          isFalse,
        );
        expect(
          offsets.read((item: item, fingerprint: movie.fingerprint)),
          Duration.zero,
        );
      }
      final group = LibraryKey(LibraryKind.movies, 'g');
      db.setProtected(group, enabled: true);
      expect(choices.read(movie), isNull);
      expect(choices.save(movie, const SubtitleChoice.none()), isFalse);
      expect(offsets.read(movie), isNull);
      expect(offsets.save(movie, Duration.zero), isFalse);
      db.unlockGroup(group);
      expect(choices.read(movie)?.digest, file.digest);
      expect(choices.read(episode)?.selected, isTrue);
      expect(choices.read(episode)?.digest, isNull);
      expect(choices.save(movie, const SubtitleChoice.none()), isTrue);
      expect(choices.read(movie)?.selected, isFalse);
      expect(offsets.read(movie), early);
      expect(offsets.save(movie, Duration.zero), isTrue);
      expect(offsets.read(movie), Duration.zero);
      expect(offsets.read(episode), late);
      expect(offsets.read(other), late);
      for (final bad in ['private-fixture', 'x' * 64, '0' * 65]) {
        expect(
          () => choices.save(movie, SubtitleChoice.file(bad)),
          throwsA(DatabaseFailure.invalid),
        );
        expect(
          () => choices.read((item: movie.item, fingerprint: bad)),
          throwsA(DatabaseFailure.invalid),
        );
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
      expect(choices.read(episode), isNull);
      expect(choices.save(episode, file), isFalse);
      expect(offsets.read(episode), isNull);
      expect(offsets.save(other, early), isFalse);
      db.reset();
      publish();
      expect(offsets.read(episode), Duration.zero);
      expect(offsets.read(other), Duration.zero);
      expect(choices.read(episode)?.selected, isFalse);
      db.close();
      expect(() => choices.read(movie), throwsA(DatabaseFailure.closed));
      expect(() => offsets.read(movie), throwsA(DatabaseFailure.closed));
    },
  );
}
