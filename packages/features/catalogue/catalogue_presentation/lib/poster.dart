part of 'catalogue_presentation.dart';

PosterCause _decodeCause(GcPosterFailure? failure) => switch (failure) {
  GcPosterFailure.animated => PosterCause.animatedImage,
  GcPosterFailure.dimensionLimit => PosterCause.dimensionLimit,
  GcPosterFailure.pixelLimit => PosterCause.pixelLimit,
  GcPosterFailure.malformed || null => PosterCause.corrupt,
};

/// Allow the shared download queue to recover an oversized image before
/// handing it to a card. Reject malformed envelopes before native inspection.
Future<PosterCause?> posterSizeFailure(PosterResult poster) async {
  final failure = poster.displayFailure;
  if (failure != null) return failure;
  final GcPosterArtwork artwork = (
    bytes: poster.bytes,
    explainFailure: null,
    localAddress: null,
  );
  final size = await artwork.inspectSize();
  return size == null ? null : _decodeCause(size);
}

/// The same bounded explanation for grid, Home and Search. The image widget
/// can also report a decode failure without forwarding the decoder error.
GcPosterArtwork? posterArtwork(PosterResult? result) {
  if (result == null) return null;
  final stage = result.stage;
  final priorFailure = result.displayFailure;
  return (
    bytes: priorFailure == null ? result.bytes : null,
    localAddress: result.localAddress,
    explainFailure: ([failure]) {
      final cause = priorFailure ?? _decodeCause(failure);
      final subject = stage == PosterStage.thumbnail ? 'Thumbnail' : 'Poster';
      final reason = switch (cause) {
        PosterCause.missing => 'is missing. Refresh the library later.',
        PosterCause.oversized =>
          'file is too large. Ask your provider for a smaller file.',
        PosterCause.dimensionLimit =>
          'is too wide or tall. Ask your provider for a smaller image.',
        PosterCause.pixelLimit =>
          'has too many pixels. Ask your provider for a smaller image.',
        PosterCause.backoff => 'service is limiting requests. Try again later.',
        PosterCause.denied =>
          'access was refused by the image service. Try again later.',
        PosterCause.unsafe => 'was blocked for safety. Contact your provider.',
        PosterCause.invalidReference => 'link is invalid. Refresh the library.',
        PosterCause.privateReference =>
          'link may contain private data. Contact your provider.',
        PosterCause.blockedOrigin =>
          'source is not allowed. Contact your provider.',
        PosterCause.redirect =>
          'redirect was blocked. Ask your provider for a direct link.',
        PosterCause.redirectLoop =>
          'redirects in a loop. Ask your provider for a direct link.',
        PosterCause.redirectLimit =>
          'redirects too many times. Ask your provider for a direct link.',
        PosterCause.redirectDowngrade =>
          'redirect would use HTTP. Ask your provider for a secure link.',
        PosterCause.redirectAmbiguous => 'redirect has no clear destination. Ask your provider for a direct link.',
        PosterCause.invalidLiteral =>
          'uses an invalid IP address. Contact your provider.',
        PosterCause.restrictedLiteral =>
          'uses a non-public IP address. Contact your provider.',
        PosterCause.posterPort =>
          'uses a blocked web port. Contact your provider.',
        PosterCause.providerMismatch =>
          'does not match the approved provider. Contact your provider.',
        PosterCause.redirectInvalidLiteral => 'redirect uses an invalid IP address. Ask your provider for a direct link.',
        PosterCause.redirectRestrictedLiteral => 'redirect uses a non-public IP address. Ask your provider for a direct link.',
        PosterCause.redirectPosterPort => 'redirect uses a blocked web port. Ask your provider for a direct link.',
        PosterCause.redirectProviderMismatch => 'redirect conflicts with provider approval. Ask your provider for a direct link.',
        PosterCause.nonPublicAddress =>
          'server failed the public address check. Contact your provider.',
        PosterCause.noAddress => 'server could not be found. Try again later.',
        PosterCause.importInvalid => 'link was rejected during import. Ask your provider for a direct image link.',
        PosterCause.importPrivate => 'link may contain private data and was not saved. Contact your provider.',
        PosterCause.unsupportedImage =>
          'format is unsupported. Ask your provider for a static image.',
        PosterCause.animatedImage =>
          'has multiple frames. Ask your provider for a static image.',
        PosterCause.corrupt => 'could not be decoded. Refresh the library.',
        PosterCause.offline => 'download failed. Check your connection.',
        PosterCause.timeout => 'download timed out. Try again later.',
        PosterCause.interrupted => 'download stopped. Check your connection.',
        PosterCause.tls => 'connection was insecure. Try again later.',
        PosterCause.response => 'service was unavailable. Try again later.',
        PosterCause.invalidResponse =>
          'service sent an invalid response. Try again later.',
        PosterCause.vaultInaccessible =>
          'checks could not access secure storage. Unlock it and try again.',
        PosterCause.vaultMissing =>
          'unavailable. No saved account. Sign in again.',
        PosterCause.vaultDenied =>
          'checks were denied. Allow access to secure storage.',
        PosterCause.vaultInvalid => 'unavailable. Saved account data is invalid. Reopen the app for recovery.',
        PosterCause.vaultFailed =>
          'unavailable. Secure storage failed. Try again later.',
        PosterCause.vaultCleanupRequired =>
          'unavailable. Reopen the app to finish account cleanup.',
        PosterCause.empty => 'service sent no image data. Try again later.',
        PosterCause.unknown => 'could not be loaded. Try again later.',
      };
      final prior = stage == PosterStage.originalAfterMissing
          ? 'No thumbnail. '
          : '';
      return '$prior$subject $reason\n(${cause.code(stage)})';
    },
  );
}
