import 'dart:io';

import 'package:database_core/database_core.dart';

const scaleFileName = 'guidecast-scale.synthetic.sqlite';
const scaleReadyName = '$scaleFileName.ready';

/// Only the completed synthetic seed can be refreshed by the release app.
/// Never follow a symlink to another database or any of its sidecars.
File? scaleFixture(Directory root, String? optIn) {
  if (optIn != 'synthetic-only') return null;
  FileSystemEntityType type(String name) =>
      FileSystemEntity.typeSync('${root.path}/$name', followLinks: false);
  if (type(scaleReadyName) != FileSystemEntityType.file ||
      type(scaleFileName) != FileSystemEntityType.file)
    return null;
  for (final suffix in ['-wal', '-shm', '-journal']) {
    final entry = type('$scaleFileName$suffix');
    if (entry != FileSystemEntityType.notFound &&
        entry != FileSystemEntityType.file)
      return null;
  }
  return File('${root.path}/$scaleFileName');
}

final scaleNow = DateTime.utc(2027, 1, 10, 12, 15);
final scaleSeedTime = scaleNow.subtract(const Duration(minutes: 1));
const scaleCounts = {
  LibraryKind.live: 20000,
  LibraryKind.movies: 100000,
  LibraryKind.series: 20000,
};
const scaleSlots = 50;
final scaleGuideStart = DateTime.utc(2027, 1, 10);

String _number(int id) => id.toString().padLeft(6, '0');

/// Use the production staging API and bounded batches on a disposable file.
/// IDs stay stable on refresh. The changed suffix distinguishes publications.
Future<void> populateScale(
  LocalDatabase db, {
  bool refresh = false,
  void Function()? publicationBoundary,
}) async {
  final suffix = refresh ? ' new' : '';
  final time = refresh ? scaleNow : scaleSeedTime;
  const groups = 100;
  for (final entry in scaleCounts.entries) {
    final kind = entry.key;
    final name = switch (kind) {
      LibraryKind.live => 'Channel',
      LibraryKind.movies => 'Movie',
      LibraryKind.series => 'Series',
    };
    final load = db.beginLoad(kind);
    try {
      await load.add([
        for (var i = 1; i <= groups; i++) GroupRow('g$i', 'Group $i'),
      ]);
      for (var i = 1; i <= entry.value; i += ChannelBatch.maximum) {
        await load.add([
          for (
            var id = i;
            id <= entry.value && id < i + ChannelBatch.maximum;
            id++
          )
            ListingRow(
              '$id',
              '$name ${_number(id)}$suffix',
              groups: ['g${(id - 1) % groups + 1}'],
              guideId: kind == LibraryKind.live ? 's$id' : null,
              format: kind == LibraryKind.movies ? 'mp4' : null,
            ),
        ]);
      }
      publicationBoundary?.call();
      await load.finish(success: time);
      publicationBoundary?.call();
    } catch (_) {
      load.rollback();
      rethrow;
    }
  }
  final load = db.beginGuideLoad(GuideSource.provider);
  final batch = <GuideEntry>[];
  try {
    for (var id = 1; id <= scaleCounts[LibraryKind.live]!; id++) {
      if (batch.length + scaleSlots + 1 > GuideLoad.maximum) {
        await load.add(batch);
        batch.clear();
      }
      final station = 's$id';
      batch.add(GuideStation(station));
      for (var slot = 0; slot < scaleSlots; slot++) {
        final from = scaleGuideStart.add(Duration(minutes: slot * 30));
        final number = (id - 1) * scaleSlots + slot + 1;
        batch.add(
          GuideInterval(
            station,
            from,
            from.add(const Duration(minutes: 30)),
            'Programme ${_number(number)}$suffix',
          ),
        );
      }
    }
    if (batch.isNotEmpty) await load.add(batch);
    publicationBoundary?.call();
    await load.finish(success: time);
    publicationBoundary?.call();
  } catch (_) {
    load.rollback();
    rethrow;
  }
}
