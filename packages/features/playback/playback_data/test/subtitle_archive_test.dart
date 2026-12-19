import 'package:database_core/database_core.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/subtitle_matching.dart';
import 'package:player_core/player_core.dart';
import 'package:test/test.dart';

void main() {
  final first = 'a' * 64;
  SubtitleArchiveEntry entry(
    int order,
    String slot, [
    List<int> bytes = const [1],
  ]) => SubtitleArchiveEntry(order: order, slot: slot, bytes: bytes);

  test('reading preserves age, replacing moves to newest, snapshots are independent', () {
    final source = [1];
    final archive = OrderedSubtitleArchive([entry(0, first, source)]);
    source[0] = 2;
    expect(archive.read(first), [1]);
    final next = [3];
    archive.write('b' * 64, next);
    next[0] = 4;
    expect(archive.read('b' * 64), [3]);
    archive.write('c' * 64, [5]);
    archive.write('d' * 64, [6]);
    archive.write('b' * 64, [7]);
    final saved = archive.snapshot;
    expect(saved[1].bytes, [5]);
    expect(saved.last.bytes, [7]);
    expect(() => saved.first.bytes[0] = 9, throwsUnsupportedError);
    expect(saved.toString(), isNot(contains(first)));
    expect(archive.read(first), [1]);
    archive.write('e' * 64, [8]);
    expect(archive.read(first), isNull);
    archive.clear();
    expect(archive.snapshot, isEmpty);
    final reopened = OrderedSubtitleArchive(saved.reversed.toList());
    expect(reopened.snapshot.map((e) => e.bytes.single), [1, 5, 6, 7]);
    reopened.write('e' * 64, [8]);
    expect(reopened.read(first), isNull);
    expect(reopened.snapshot.map((e) => e.bytes.single), [5, 6, 7, 8]);
  });

  test('invalid private snapshots and writes use fixed redacted failures', () {
    final oversized = List.filled(SubtitleDocument.maxBytes + 1, 1);
    final valid = entry(0, first);
    final archive = OrderedSubtitleArchive([valid]);
    for (final invalid in [
      entry(1, 'private-marker'),
      entry(1, first, []),
      entry(1, first, [-1]),
      entry(1, first, [256]),
      entry(1, first, oversized),
    ]) {
      expect(
        () => archive.write(invalid.slot, invalid.bytes),
        throwsA(SubtitleSearchProblem.archiveWrite),
      );
      expect(archive.read(first), [1]);
      expect(
        () => OrderedSubtitleArchive([invalid]),
        throwsA(SubtitleSearchProblem.fileRead),
      );
    }
    for (final invalid in [
      [valid, entry(0, 'b' * 64)],
      [valid, entry(1, first)],
      [entry(-1, first)],
      [entry(SubtitleChoices.archiveLimit, first)],
      List.filled(SubtitleChoices.archiveLimit + 1, valid),
    ]) {
      expect(
        () => OrderedSubtitleArchive(invalid),
        throwsA(SubtitleSearchProblem.fileRead),
      );
    }
    expect(SubtitleSearchProblem.fileRead.code, 'OS819');
    expect(SubtitleSearchProblem.archiveWrite.code, 'OS921');
  });
}
