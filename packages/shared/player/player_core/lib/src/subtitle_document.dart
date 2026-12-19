part of '../player_core.dart';

/// Failure categories contain no input text, selectors or native details.
enum SubtitleLoadFailure {
  size,
  encoding,
  syntax,
  timing,
  empty,
  text,
  stale,
  unsupported,
  limit,
  allocation,
  registration,
  reader,
  load,
  restoreReader,
  track,
  delay,
  selection,
  unknown,
}

/// One immutable file. Only strict, plain, non-overlapping UTF-8 SubRip cues
/// cross the native boundary. No metadata, paths, formatting or renderer
/// instructions. Keep the original octets for exact per-file identity.
final class SubtitleDocument {
  SubtitleDocument._(this.bytes);

  static const maxBytes = 256 * 1024;
  static const maxCues = 4096;
  final Uint8List bytes;

  static final _index = RegExp(r'^[0-9]{1,6}$');
  static final _stamp = RegExp(
    r'^(\d\d):([0-5]\d):([0-5]\d),(\d\d\d) --> '
    r'(\d\d):([0-5]\d):([0-5]\d),(\d\d\d)$',
  );
  static final _unsafe = RegExp(
    r'[{}<>\\\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069\ufeff]',
  );
  static final _visible = RegExp(r'[\p{L}\p{N}\p{P}\p{S}]', unicode: true);

  static int _milliseconds(RegExpMatch match, int i) =>
      int.parse(match[i]!) * 3600000 +
      int.parse(match[i + 1]!) * 60000 +
      int.parse(match[i + 2]!) * 1000 +
      int.parse(match[i + 3]!);

  /// [checkText] may reject a caption line by throwing. It runs synchronously
  /// on plain cue text only, never on sequence numbers or timestamps.
  factory SubtitleDocument.subRip(
    List<int> source, {
    void Function(String line)? checkText,
  }) {
    final length = source.length;
    if (length == 0) throw SubtitleLoadFailure.empty;
    if (length > maxBytes) throw SubtitleLoadFailure.size;
    final copy = Uint8List(length);
    for (var i = 0; i < length; i++) {
      final byte = source[i];
      if (byte < 0 || byte > 255) throw SubtitleLoadFailure.encoding;
      copy[i] = byte;
    }
    late final String decoded;
    try {
      decoded = utf8.decode(copy);
    } on FormatException {
      throw SubtitleLoadFailure.encoding;
    }
    final lines = decoded.replaceAll('\r\n', '\n').split('\n');
    var i = 0, cues = 0, end = 0;
    while (i < lines.length) {
      if (lines[i].isEmpty) {
        i++;
        continue;
      }
      if (++cues > maxCues) throw SubtitleLoadFailure.size;
      if (!_index.hasMatch(lines[i++]) || i == lines.length) {
        throw SubtitleLoadFailure.syntax;
      }
      final stamp = _stamp.firstMatch(lines[i++]);
      if (stamp == null) throw SubtitleLoadFailure.syntax;
      final start = _milliseconds(stamp, 1);
      final stop = _milliseconds(stamp, 5);
      if (start < end || stop <= start) throw SubtitleLoadFailure.timing;
      end = stop;
      var count = 0;
      while (i < lines.length && lines[i].isNotEmpty) {
        final line = lines[i++];
        if (++count > 4 || line.length > 160) throw SubtitleLoadFailure.size;
        if (_unsafe.hasMatch(line)) throw SubtitleLoadFailure.text;
        if (!_visible.hasMatch(line)) throw SubtitleLoadFailure.empty;
        checkText?.call(line);
      }
      if (count == 0) throw SubtitleLoadFailure.empty;
    }
    if (cues == 0) throw SubtitleLoadFailure.empty;
    return SubtitleDocument._(copy.asUnmodifiableView());
  }

  @override
  String toString() => '[private subtitles]';
}

/// Optional on-demand capability. The caller rechecks item access before
/// supplying an already validated document. Report selection through the
/// normal track stream. Re-adding the same bytes selects the existing track.
abstract interface class SubtitleAttachment {
  void attachSubtitle(SubtitleDocument file, {required TracksChanged expected});
}
