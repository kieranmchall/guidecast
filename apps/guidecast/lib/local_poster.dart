import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:catalogue_presentation/catalogue_presentation.dart'
    show posterArtwork;
import 'package:design_system/design_system.dart';

/// The title and image projection shared by Home and Search.
final class LocalPoster implements GcPosterLoader {
  const LocalPoster(this.detail, this._read);
  @override
  final String? detail;
  final Future<PosterResult?> Function(Future<void>) _read;
  @override
  get load =>
      (Future<void> released) async => posterArtwork(await _read(released));
}
