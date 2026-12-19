import 'package:player_core/player_core.dart';

abstract final class UnsupportedChecks {
  // Called only for a tag the parser has already rejected. Never report
  // an arbitrary tag name, attribute, reference or exception message.
  static UnsupportedCause feature(String line) {
    final separator = line.indexOf(':');
    return switch (separator < 0 ? line : line.substring(0, separator)) {
      '#EXT-X-STREAM-INF' ||
      '#EXT-X-I-FRAME-STREAM-INF' => UnsupportedCause.masterPlaylist,
      '#EXT-X-MEDIA' => UnsupportedCause.alternateRendition,
      '#EXT-X-KEY' || '#EXT-X-SESSION-KEY' => UnsupportedCause.key,
      '#EXT-X-BYTERANGE' => UnsupportedCause.byteRange,
      '#EXT-X-DISCONTINUITY' ||
      '#EXT-X-DISCONTINUITY-SEQUENCE' => UnsupportedCause.discontinuity,
      '#EXT-X-MAP' => UnsupportedCause.initMap,
      _ => UnsupportedCause.unknownFeature,
    };
  }

  static UnsupportedCause? tracks(int count) =>
      count > 256 ? UnsupportedCause.trackLimit : null;

  static UnsupportedCause? frame(int width, int height) =>
      width > 8192 || height > 8192 || width * height > 4096 * 2160
      ? UnsupportedCause.frameLimit
      : null;
}

/// Only classify signals before first playback. Neither an unsuccessful
/// open nor a native error identifies a codec or authentication problem.
final class LiveStartup {
  LiveStartup(this._format);
  final StreamFormat _format;
  bool _played = false, _emptyInput = false;

  void started() => _played = true;
  void endOfInput(int offset) => _emptyInput = offset == 0;

  // gc_event reports a generic native failure (-1) or clean EOF (3).
  UnsupportedMedia? event(int value) => switch (value) {
    -1 => _failure(UnsupportedCause.playerError),
    3 => _failure(UnsupportedCause.earlyEnd),
    _ => null,
  };

  UnsupportedMedia? deadline() => _failure(UnsupportedCause.startupTimeout);

  UnsupportedMedia? _failure(UnsupportedCause cause) => _played
      ? null
      : UnsupportedMedia(
          _format,
          UnsupportedOperation.open,
          _emptyInput ? UnsupportedCause.emptyInput : cause,
        );
}

extension UnsupportedResult on UnsupportedMedia {
  String? get result {
    final kind = switch (format) {
      StreamFormat.hls => 'hls',
      StreamFormat.transportStream => 'ts',
      _ => null,
    };
    return kind == null
        ? null
        : 'unsupported.$kind.${operation.code}.${cause.stage.code}.${cause.code}';
  }
}
