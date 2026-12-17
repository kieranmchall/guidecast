import 'model.dart';

/// Grant HTTP only after consent for the specific scheme, host and port.
/// Build a new policy and client when the active account or consent changes.
final class OriginPolicy {
  OriginPolicy({Iterable<Uri> consentedHttp = const []})
    : _httpOrigins = {
        for (final uri in consentedHttp)
          if (_valid(uri) && uri.scheme == 'http') uri.origin,
      };

  final Set<String> _httpOrigins;

  static bool _valid(Uri uri) =>
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.hasAuthority &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment &&
      uri.port > 0 &&
      uri.port <= 65535;

  bool allows(Uri uri) =>
      _valid(uri) &&
      (uri.scheme == 'https' || _httpOrigins.contains(uri.origin));

  /// A URL can itself contain credentials. Even without an Authorization
  /// header, never forward a request or media subrequest across origins.
  bool allowsForwarding(Uri source, Uri destination) =>
      allows(source) &&
      allows(destination) &&
      source.origin == destination.origin;

  /// Validate the shape of a *candidate* stream destination. This does not
  /// approve a request or change the HTTP consent of any other client.
  bool isMediaCandidate(Uri source, Uri target) =>
      allows(source) &&
      _valid(target) &&
      !target.authority.contains('@') &&
      !target.hasQuery &&
      target.origin != source.origin &&
      (source.scheme != 'https' || target.scheme == 'https') &&
      RegExp(r'^[a-zA-Z0-9.-]+$').hasMatch(target.host);

  Uri redirect(Uri source, String location) {
    if (location.trim().isEmpty) throw NetworkFailure.refused;
    try {
      final target = source.resolve(location);
      if (allowsForwarding(source, target)) return target;
    } on FormatException {
      // The parser's diagnostic would include the untrusted Location value.
    }
    throw NetworkFailure.refused;
  }
}
