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

/// An opaque, revocable link to a separately managed private archive.
/// No file data, external identifiers or service credentials.
typedef SubtitleBinding = ({String nonce, String proof});

/// Embedded selection clears any remembered file. Only an explicit Off
/// should override the player's default on a later tune.
final class SubtitleChoice {
  const SubtitleChoice.none() : selected = false, digest = null, binding = null;
  const SubtitleChoice.off() : selected = true, digest = null, binding = null;
  const SubtitleChoice.file(String file, {this.binding})
    : selected = true,
      digest = file;
  final SubtitleBinding? binding;
  final bool selected;
  final String? digest;
}

final class SubtitleChoices {
  SubtitleChoices({
    required SubtitleChoice? Function(SubtitleKey) read,
    required bool Function(SubtitleKey, SubtitleChoice) save,
    required this.revokeArchive,
    required this.archiveSample,
  }) : _read = read,
       _save = save;
  static const archiveLimit = 4;
  final void Function() revokeArchive;
  // One anonymous proof suffices to detect a rotated grant on first use.
  final SubtitleBinding? Function() archiveSample;

  void _check(SubtitleChoice? choice) {
    _checkSubtitleDigest(choice?.digest);
    if (choice?.binding case final link?) {
      _checkSubtitleDigest(link.nonce);
      _checkSubtitleDigest(link.proof);
    }
  }

  final SubtitleChoice? Function(SubtitleKey) _read;
  final bool Function(SubtitleKey, SubtitleChoice) _save;

  /// Null means the movie or episode is no longer accessible.
  SubtitleChoice? read(SubtitleKey key) {
    _checkSubtitleDigest(key.fingerprint);
    final result = _read(key);
    _check(result);
    return result;
  }

  bool save(SubtitleKey key, SubtitleChoice choice) {
    _checkSubtitleDigest(key.fingerprint);
    _check(choice);
    return _save(key, choice);
  }
}
