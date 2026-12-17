import 'package:guide_domain/guide_domain.dart';
import 'package:test/test.dart';

void main() {
  final start = DateTime.utc(2026, 12, 31, 23);
  DateTime at(int minute) => start.add(Duration(minutes: minute));
  test('fill gaps, clip long shows and split at midnight without overlapping cells', () {
    final long = Programme('Long', at(-500), at(100));
    final bulletin = Programme('News', at(55), at(70));
    final other = Programme('Other', at(55), at(65));
    final cells = scheduleSlots(start, at(120), [long, bulletin, other]);
    expect(cells.map((e) => e.show), [long, bulletin, long, null]);
    expect(cells.map((e) => e.from), [start, at(55), at(70), at(100)]);
    expect(cells.first.show!.start, at(-500));
    expect(cells[1].contains(at(60)), isTrue);
    expect(cells[1].contains(at(70)), isFalse);
    expect(cells.last.until, at(120));
  });
  test('a channel without listings still spans the viewport', () {
    final slot = scheduleSlots(start, at(120), []).single;
    expect(slot.show, isNull);
    expect(slot.contains(at(90)), isTrue);
  });
}
