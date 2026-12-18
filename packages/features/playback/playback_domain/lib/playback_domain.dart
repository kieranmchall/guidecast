/// The provider's episode ID is independent of list order and display number.
typedef EpisodeSelection = ({
  String id,
  String title,
  int? season,
  int? number,
});

final class OnDemandTarget {
  const OnDemandTarget(
    this.providerId,
    this.title, {
    required this.format,
    this.episode,
  });
  final String providerId, title;
  final String? format;
  final EpisodeSelection? episode;
  String get identity {
    final row = episode;
    if (row == null) return title;
    return [
      title,
      if (row.season != null) 'Season ${row.season}',
      if (row.number != null) 'Episode ${row.number}',
      row.title,
    ].join(' · ');
  }

  String get streamId => episode?.id ?? providerId;
  static final _id = RegExp(r'^[1-9][0-9]*$');
  bool get supported =>
      // The show ID is an opaque cache key, never part of a media path.
      _id.hasMatch(streamId) &&
      const {'mp4', 'mkv'}.contains(format?.trim().toLowerCase());
}

/// Terminal display errors are separate from input format and transport.
enum VideoProblem {
  videoRegistry('VIDEO-REGISTRY'),
  videoContext('VIDEO-CONTEXT'),
  videoTexture('VIDEO-TEXTURE'),
  videoRenderer('VIDEO-RENDERER'),
  videoSurface('VIDEO-SURFACE'),
  videoDraw('VIDEO-DRAW'),
  videoOutput('VIDEO-OUTPUT');

  const VideoProblem(this.code);
  final String code;
}

enum OnDemandPhase {
  loading,
  playing,
  paused,
  buffering,
  failed,
  denied,
  redirectBlocked,
  unsupported,
  rejected,
  refused,
  cancelled,
  videoRegistry(VideoProblem.videoRegistry),
  videoContext(VideoProblem.videoContext),
  videoTexture(VideoProblem.videoTexture),
  videoRenderer(VideoProblem.videoRenderer),
  videoSurface(VideoProblem.videoSurface),
  videoDraw(VideoProblem.videoDraw),
  videoOutput(VideoProblem.videoOutput),
  ended;

  const OnDemandPhase([this.videoProblem]);
  final VideoProblem? videoProblem;

  bool get terminal => switch (this) {
    loading || playing || paused || buffering => false,
    _ => true,
  };
}

/// Public playback state. Identity comes from the authorised catalogue row,
/// never from the player or its media tags. An update replaces all fields,
/// including values which became unavailable during a quality change.
final class PlaybackInformation {
  const PlaybackInformation(
    this.generation,
    this.identity, {
    this.codec,
    this.width,
    this.height,
    this.fps,
  });
  final int generation;
  final String identity;
  final String? codec;
  final int? width, height;
  final double? fps;

  String get format {
    final rate = fps;
    final resolution = width != null && height != null
        ? '$width × $height'
        : 'Resolution unavailable';
    final frames = rate == null || !rate.isFinite || rate <= 0
        ? 'Frame rate unavailable'
        : '${rate.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '')} fps';
    return [codec ?? 'Codec unavailable', resolution, frames].join(' · ');
  }
}

typedef OnDemandProgress = ({
  PlaybackInformation? information,
  OnDemandPhase phase,
  Duration position,
  bool seek,
});

abstract interface class OnDemandSession {
  Stream<OnDemandProgress> play(OnDemandTarget item, bool Function() allowed);
  void pause(bool value);
  void seek(Duration position);
  void stop();
}

/// Local provider identity only. No address or account data crosses this API.
final class LiveChannel {
  LiveChannel(this.id, {this.label}) {
    if (!RegExp(r'^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,127}$').hasMatch(id)) {
      throw const FormatException('Invalid channel identity');
    }
  }
  final String id;
  final String? label;
}

enum LiveFormat { hls, transportStream }

enum LiveEvent {
  playing,
  buffering,
  interrupted,
  incompatible,
  rejected,
  blocked,
  redirectBlocked,
  providerLimit,
  failed,
}

/// A failed tune may provide a fixed terminal output cause before release.
abstract interface class VideoFailureSource {
  VideoProblem? get videoProblem;
}

/// One attempt at a time. Stop invalidates pending resolution synchronously.
abstract interface class LiveTransport {
  PlaybackInformation? get information;
  Stream<LiveEvent> start(LiveChannel channel, LiveFormat format);
  void stop();
}
