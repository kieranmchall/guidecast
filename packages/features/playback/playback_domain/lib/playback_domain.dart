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
  String get streamId => episode?.id ?? providerId;
  static final _id = RegExp(r'^[1-9][0-9]*$');
  bool get supported =>
      // The show ID is an opaque cache key, never part of a media path.
      _id.hasMatch(streamId) &&
      const {'mp4', 'mkv'}.contains(format?.trim().toLowerCase());
}

enum OnDemandPhase {
  loading,
  playing,
  paused,
  buffering,
  failed,
  denied,
  ended,
}

typedef OnDemandProgress = ({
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
