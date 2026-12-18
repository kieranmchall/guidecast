import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:player_core/player_core.dart';

String subtitleDigest(SubtitleDocument file) =>
    sha256.convert(file.bytes).toString();

/// Use only the representation already being played. A missing, weak,
/// malformed or ambiguous validator cannot identify a file across sessions.
/// The provider item is scoped separately by the private account database.
final class EmbeddedSubtitles {
  EmbeddedSubtitles._(this._file);
  final String _file;
  String get videoFingerprint => _file;

  static final _strong = RegExp(r'^"[!#-~]{1,256}"$');

  static EmbeddedSubtitles? identify(
    StreamFormat format,
    int bytes,
    List<String>? tags,
  ) {
    if ((format != StreamFormat.mp4 && format != StreamFormat.mkv) ||
        bytes <= 0 ||
        tags == null ||
        tags.length != 1 ||
        !_strong.hasMatch(tags.single))
      return null;
    final container = format == StreamFormat.mp4 ? 'mp4' : 'mkv';
    final digest = sha256.convert(
      utf8.encode('embedded/v1/$container/$bytes/${tags.single}'),
    );
    return EmbeddedSubtitles._(digest.toString());
  }

  /// A later response can only confirm the original representation. Never
  /// adopt a replacement validator for a tune containing mixed bytes.
  EmbeddedSubtitles? confirm(
    StreamFormat format,
    int bytes,
    List<String>? tags,
  ) => identify(format, bytes, tags)?._file == _file ? this : null;

  /// Ordinal within a specific embedded track list, never just the language.
  String? fingerprint(int? id, {String? external}) {
    if (id == null || id <= 0) return null;
    final key = external == null
        ? '$_file/$id'
        : 'external/v1/$_file/$external';
    return sha256.convert(ascii.encode(key)).toString();
  }
}
