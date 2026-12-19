part of 'catalogue_presentation.dart';

/// The same bounded explanation for grid, Home and Search. The image widget
/// can also report a decode failure without forwarding the decoder error.
GcPosterArtwork? posterArtwork(PosterResult? result) {
  if (result == null) return null;
  final stage = result.stage;
  final cause = result.failure ?? PosterCause.corrupt;
  return (
    bytes: result.bytes,
    explainFailure: () {
      final subject = stage == PosterStage.thumbnail ? 'Thumbnail' : 'Poster';
      final reason = switch (cause) {
        PosterCause.missing => 'is missing. Refresh the library later.',
        PosterCause.oversized => 'is too large. Refresh the library later.',
        PosterCause.denied =>
          'access was refused by the image service. Try again later.',
        PosterCause.unsafe => 'was blocked for safety. Refresh the library.',
        PosterCause.corrupt => 'could not be decoded. Refresh the library.',
        PosterCause.offline => 'download failed. Check your connection.',
        PosterCause.timeout => 'download timed out. Try again later.',
        PosterCause.interrupted => 'download stopped. Check your connection.',
        PosterCause.tls => 'connection was insecure. Try again later.',
        PosterCause.response => 'service was unavailable. Try again later.',
        PosterCause.invalidResponse =>
          'service sent an invalid response. Try again later.',
        PosterCause.vault =>
          'checks could not access secure storage. Reopen the app.',
        PosterCause.unknown => 'could not be loaded. Try again later.',
      };
      final prior = stage == PosterStage.originalAfterMissing
          ? 'No thumbnail. '
          : '';
      return '$prior$subject $reason\n(${cause.code(stage)})';
    },
  );
}
