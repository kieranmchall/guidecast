part of '../player_core.dart';

/// Only typed media facts may cross the adapter, never playlist or server data.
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
  render('render'),
  startup('startup');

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
  frameLimit(UnsupportedStage.render, 'frameLimit'),
  emptyInput(UnsupportedStage.startup, 'emptyInput'),
  playerError(UnsupportedStage.startup, 'playerError'),
  startupTimeout(UnsupportedStage.startup, 'startupTimeout'),
  earlyEnd(UnsupportedStage.startup, 'earlyEnd');

  const UnsupportedCause(this.stage, this.code);
  final UnsupportedStage stage;
  final String code;
}

final class UnsupportedMedia {
  const UnsupportedMedia(this.format, this.operation, this.cause);
  final StreamFormat format;
  final UnsupportedOperation operation;
  final UnsupportedCause cause;
}
