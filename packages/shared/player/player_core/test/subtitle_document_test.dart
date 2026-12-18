import 'dart:convert';
import 'dart:typed_data';

import 'package:player_core/player_core.dart';
import 'package:test/test.dart';

const stamp = '00:00:01,000 --> 00:00:02,000';
const block = '1\n$stamp\nAlpha 5\n';
Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  test('source and aliases cannot change the original file bytes', () {
    const s =
        '\ufeff1\r\n$stamp\r\n你好\r\nFirst\r\n\r\n2\r\n00:00:02,000 --> 00:01:10,500\r\nSecond\r\n';
    final raw = bytes(s);
    final file = SubtitleDocument.subRip(raw);
    raw.fillRange(0, raw.length, 0);
    expect(file.bytes, bytes(s));
    expect(() => file.bytes[0] = 0, throwsUnsupportedError);
    expect(
      () => file.bytes.buffer.asUint8List()[0] = 0,
      throwsUnsupportedError,
    );
    expect(file.toString(), '[private subtitles]');
  });
  test('the optional check sees only plain caption lines, in order', () {
    final lines = <String>[];
    final source = bytes('\ufeff1\r\n$stamp\r\nFirst\r\nSecond\r\n');
    final document = SubtitleDocument.subRip(source, checkText: lines.add);
    expect(lines, ['First', 'Second']);
    expect(document.bytes, source);
    expect(
      () => SubtitleDocument.subRip(
        source,
        checkText: (_) => throw StateError('blocked'),
      ),
      throwsStateError,
    );
    expect(
      () => SubtitleDocument.subRip(
        bytes('1\n$stamp\n<i>X</i>'),
        checkText: lines.add,
      ),
      throwsA(SubtitleLoadFailure.text),
    );
    expect(lines, ['First', 'Second']);
  });

  test('invalid bytes, oversized input and truncated blocks fail closed', () {
    for (final invalid in [-207, 305]) {
      expect(
        () => SubtitleDocument.subRip([invalid, ...bytes(block).skip(1)]),
        throwsA(SubtitleLoadFailure.encoding),
      );
    }
    expect(
      () => SubtitleDocument.subRip(Uint8List.fromList([255])),
      throwsA(SubtitleLoadFailure.encoding),
    );
    expect(
      () => SubtitleDocument.subRip(Uint8List(SubtitleDocument.maxBytes + 1)),
      throwsA(SubtitleLoadFailure.size),
    );
    for (final (source, issue) in <(String, SubtitleLoadFailure)>[
      ('', SubtitleLoadFailure.empty),
      ('\n\n', SubtitleLoadFailure.empty),
      ('1\n$stamp\n', SubtitleLoadFailure.empty),
      ('1\n$stamp\n \t\n', SubtitleLoadFailure.text),
      ('1\n$stamp\n\u200b\n', SubtitleLoadFailure.empty),
      ('1\n$stamp\n   \n', SubtitleLoadFailure.empty),
      ('3', SubtitleLoadFailure.syntax),
      ('$stamp\nX', SubtitleLoadFailure.syntax),
      ('1\n00:00:65,000 --> 00:00:66,000\nX', SubtitleLoadFailure.syntax),
      ('1\n00:00:01,000 --> 00:00:01,000\nX', SubtitleLoadFailure.timing),
      ('1\n00:00:02,000 --> 00:00:01,000\nX', SubtitleLoadFailure.timing),
      ('$block\n$block', SubtitleLoadFailure.timing),
      ('$block$block', SubtitleLoadFailure.text),
      ('$block\n1\n$stamp', SubtitleLoadFailure.timing),
      ('1\n$stamp\n' + 'X' * 161, SubtitleLoadFailure.size),
      ('1\n$stamp\n' + 'A\n' * 5, SubtitleLoadFailure.size),
      for (final mark in [
        '{x}',
        r'\N',
        '<b>',
        '-->',
        '\x00',
        '\u202e',
        '\u2066',
        '\r',
      ])
        ('1\n$stamp\nprivate$mark', SubtitleLoadFailure.text),
    ]) {
      expect(() => SubtitleDocument.subRip(bytes(source)), throwsA(issue));
    }
  });
}
