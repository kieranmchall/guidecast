import 'package:playback_domain/subtitle_matching.dart';
import 'package:vault_core/vault_core.dart';

/// Check every adapter before publishing results. A rounded rate can echo
/// private text even when the original number contains different digits.
void checkSubtitleMetadata(SubtitleMetadata value, SecretEchoCheck echoes) {
  final number = value.number;
  if ([
    value.title,
    value.language,
    value.release,
    value.alternate,
    value.episodeTitle,
    value.feedLabel,
    value.movieId?.value,
    value.seriesId?.value,
    value.episodeId?.value,
    value.year?.toString(),
    if (number != null) ...[
      number.$1.toString(),
      number.$2.toString(),
      'S${number.$1} E${number.$2}',
    ],
    value.framesPerSecond?.toString(),
    subtitleFrameRate(value.framesPerSecond),
  ].whereType<String>().any(echoes.containsCredential)) {
    throw SubtitleSearchProblem.searchPrivate;
  }
}
