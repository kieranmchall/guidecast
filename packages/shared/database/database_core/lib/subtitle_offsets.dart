part of 'database_core.dart';

/// A movie or individual episode plus the exact media and subtitle selection.
/// The player supplies only a SHA-256 digest, never a name, path or validator.
typedef SubtitleKey = ({ProgressKey item, String fingerprint});

final class SubtitleOffsets {
  SubtitleOffsets({
    required Duration? Function(SubtitleKey) read,
    required bool Function(SubtitleKey, Duration) save,
  }) : _read = read,
       _save = save;

  final Duration? Function(SubtitleKey) _read;
  final bool Function(SubtitleKey, Duration) _save;
  static final _digest = RegExp(r'^[0-9a-f]{64}$');
  static const limit = Duration(seconds: 30);

  void _checkKey(SubtitleKey key) {
    if (!_digest.hasMatch(key.fingerprint)) throw DatabaseFailure.invalid;
  }

  void _checkValue(Duration value) {
    if (value.abs() > limit ||
        value.inMicroseconds % Duration.microsecondsPerMillisecond != 0) {
      throw DatabaseFailure.invalid;
    }
  }

  /// Inaccessible items return null. A new selection starts at zero.
  Duration? read(SubtitleKey key) {
    _checkKey(key);
    final value = _read(key);
    if (value != null) _checkValue(value);
    return value;
  }

  /// Zero removes only this correction. Lost access returns false.
  bool save(SubtitleKey key, Duration value) {
    _checkKey(key);
    _checkValue(value);
    return _save(key, value);
  }
}
