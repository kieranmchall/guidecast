part of 'database_core.dart';

/// Movie or individual episode plus the exact video (choices) or exact
/// video and subtitle pair (timing).
/// The player supplies only a SHA-256 digest, never a name, path or validator.
typedef SubtitleKey = ({ProgressKey item, String fingerprint});

final _subtitleDigest = RegExp(r'^[0-9a-f]{64}$');

void _checkSubtitleDigest(String? digest) {
  if (digest != null && !_subtitleDigest.hasMatch(digest)) {
    throw DatabaseFailure.invalid;
  }
}

final class SubtitleOffsets {
  SubtitleOffsets({
    required Duration? Function(SubtitleKey) read,
    required bool Function(SubtitleKey, Duration) save,
  }) : _read = read,
       _save = save;

  final Duration? Function(SubtitleKey) _read;
  final bool Function(SubtitleKey, Duration) _save;
  static const limit = Duration(seconds: 30);

  void _checkValue(Duration value) {
    if (value.abs() > limit ||
        value.inMicroseconds % Duration.microsecondsPerMillisecond != 0) {
      throw DatabaseFailure.invalid;
    }
  }

  /// Inaccessible items return null. A new selection starts at zero.
  Duration? read(SubtitleKey key) {
    _checkSubtitleDigest(key.fingerprint);
    final value = _read(key);
    if (value != null) _checkValue(value);
    return value;
  }

  /// Zero removes only this correction. Lost access returns false.
  bool save(SubtitleKey key, Duration value) {
    _checkSubtitleDigest(key.fingerprint);
    _checkValue(value);
    return _save(key, value);
  }
}

/// Embedded selection clears any remembered file. Only an explicit Off
/// should override the player's default on a later tune.
final class SubtitleChoice {
  const SubtitleChoice.none() : selected = false, digest = null;
  const SubtitleChoice.off() : selected = true, digest = null;
  const SubtitleChoice.file(String file) : selected = true, digest = file;
  final bool selected;
  final String? digest;
}

final class SubtitleChoices {
  SubtitleChoices({
    required SubtitleChoice? Function(SubtitleKey) read,
    required bool Function(SubtitleKey, SubtitleChoice) save,
  }) : _read = read,
       _save = save;
  final SubtitleChoice? Function(SubtitleKey) _read;
  final bool Function(SubtitleKey, SubtitleChoice) _save;

  /// Null means the movie or episode is no longer accessible.
  SubtitleChoice? read(SubtitleKey key) {
    _checkSubtitleDigest(key.fingerprint);
    final result = _read(key);
    _checkSubtitleDigest(result?.digest);
    return result;
  }

  bool save(SubtitleKey key, SubtitleChoice choice) {
    _checkSubtitleDigest(key.fingerprint);
    _checkSubtitleDigest(choice.digest);
    return _save(key, choice);
  }
}
