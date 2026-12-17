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

  /// Shape only. Media transport must also check the active tune, credentials,
  /// and connect directly to a validated public address. Normal grants persist
  /// only for the original provider. HTTP never follows an HTTPS request.
  bool isMediaCandidate(Uri source, Uri target) =>
      allows(source) &&
      _valid(target) &&
      target.origin != source.origin &&
      !target.authority.contains('@') &&
      !target.hasQuery &&
      (source.scheme != 'https' || target.scheme == 'https') &&
      target.path.length > 1 &&
      RegExp(r'^/[a-zA-Z0-9._~/-]+$').hasMatch(target.path) &&
      !target.path.contains('//') &&
      target.host.length <= 253 &&
      target.host.contains('.') &&
      !RegExp(
        r'(?:^|\.)(?:localhost|local|home|internal|lan|onion|invalid|test|example)$',
      ).hasMatch(target.host) &&
      target.host
          .split('.')
          .every(
            (part) =>
                RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$')
                    .hasMatch(part),
          );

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
