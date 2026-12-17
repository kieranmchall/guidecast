final class MovieTarget {
  const MovieTarget(this.providerId, this.title, {required this.format});
  final String providerId, title;
  final String? format;
  bool get supported =>
      RegExp(r"^[1-9][0-9]*$").hasMatch(providerId) &&
      const {'mp4', 'mkv'}.contains(format?.trim().toLowerCase());
}

enum MoviePhase { loading, playing, paused, buffering, failed, denied, ended }

typedef MovieProgress = ({MoviePhase phase, Duration position, bool seek});

abstract interface class MovieSession {
  Stream<MovieProgress> play(MovieTarget item, bool Function() allowed);
  void pause(bool value);
  void seek(Duration position);
  void stop();
}
