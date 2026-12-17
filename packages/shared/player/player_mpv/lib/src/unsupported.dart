import 'package:player_core/player_core.dart';

/// Internal diagnostic values. Only fixed tokens may cross the adapter.
enum UnsupportedOperation {
  open('open'),
  refresh('refresh'),
  player('player');

  const UnsupportedOperation(this.code);
  final String code;
}

enum UnsupportedStage {
  response('response'),
  manifest('manifest'),
  tracks('tracks'),
  render('render');

  const UnsupportedStage(this.code);
  final String code;
}

enum UnsupportedCause {
  missing(UnsupportedStage.response, 'http404'),
  mediaType(UnsupportedStage.response, 'http415'),
  oversized(UnsupportedStage.manifest, 'oversized'),
  invalidEncoding(UnsupportedStage.manifest, 'invalidEncoding'),
  invalidHeader(UnsupportedStage.manifest, 'invalidHeader'),
  invalidSequence(UnsupportedStage.manifest, 'invalidSequence'),
  invalidTargetDuration(UnsupportedStage.manifest, 'invalidTargetDuration'),
  targetLimit(UnsupportedStage.manifest, 'targetLimit'),
  missingDuration(UnsupportedStage.manifest, 'missingDuration'),
  missingSegment(UnsupportedStage.manifest, 'missingSegment'),
  afterEnd(UnsupportedStage.manifest, 'afterEnd'),
  empty(UnsupportedStage.manifest, 'empty'),
  masterPlaylist(UnsupportedStage.manifest, 'masterPlaylist'),
  alternateRendition(UnsupportedStage.manifest, 'alternateRendition'),
  key(UnsupportedStage.manifest, 'key'),
  byteRange(UnsupportedStage.manifest, 'byteRange'),
  discontinuity(UnsupportedStage.manifest, 'discontinuity'),
  initMap(UnsupportedStage.manifest, 'initMap'),
  unknownFeature(UnsupportedStage.manifest, 'unknownFeature'),
  trackLimit(UnsupportedStage.tracks, 'trackLimit'),
  frameLimit(UnsupportedStage.render, 'frameLimit');

  const UnsupportedCause(this.stage, this.code);
  final UnsupportedStage stage;
  final String code;

  // Called only for a tag the parser has already rejected. Never report
  // an arbitrary tag name, attribute, reference or exception message.
  static UnsupportedCause feature(String line) {
    final separator = line.indexOf(':');
    return switch (separator < 0 ? line : line.substring(0, separator)) {
      '#EXT-X-STREAM-INF' || '#EXT-X-I-FRAME-STREAM-INF' => masterPlaylist,
      '#EXT-X-MEDIA' => alternateRendition,
      '#EXT-X-KEY' || '#EXT-X-SESSION-KEY' => key,
      '#EXT-X-BYTERANGE' => byteRange,
      '#EXT-X-DISCONTINUITY' ||
      '#EXT-X-DISCONTINUITY-SEQUENCE' => discontinuity,
      '#EXT-X-MAP' => initMap,
      _ => unknownFeature,
    };
  }

  static UnsupportedCause? tracks(int count) => count > 256 ? trackLimit : null;

  static UnsupportedCause? frame(int width, int height) =>
      width > 8192 || height > 8192 || width * height > 4096 * 2160
      ? frameLimit
      : null;
}

final class UnsupportedMedia {
  const UnsupportedMedia(this.format, this.operation, this.cause);
  final StreamFormat format;
  final UnsupportedOperation operation;
  final UnsupportedCause cause;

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
