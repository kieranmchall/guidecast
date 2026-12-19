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

  /// This exception is only for pinned, anonymous poster GETs. Always compare
  /// the provider host with the original account, including after a CDN hop.
  bool allowsPoster(PosterAccess access, Uri target) {
    final provider = access.provider;
    if (!allows(provider) ||
        !_valid(target) ||
        target.hasQuery ||
        target.authority.contains('@') ||
        !_staticImage.hasMatch(target.path) ||
        !access.publicReference(target.toString())) {
      return false;
    }
    if (target.host == provider.host) {
      return target.origin == provider.origin ||
          (provider.scheme == 'http' &&
              target.scheme == 'https' &&
              target.port == 443);
    }
    // An absolute DNS name and its spelling without the final dot must
    // never turn an unapproved provider port into an external image host.
    if (provider.host == '${target.host}.') return false;
    return target.port == (target.scheme == 'http' ? 80 : 443) &&
        _publicImageHost(target.host);
  }

  // Check the raw spelling before Uri.resolve can normalise an ambiguous
  // authority, backslash, escape, empty user info or malformed port away.
  static final _posterLocation = RegExp(
    r'^(?:(?:https?:)?//[a-z0-9.-]+(?::[0-9]{1,5})?/|/?)'
    r'(?:[a-z0-9_-]+/|\.\.?/)*[a-z0-9_.-]+$',
    caseSensitive: false,
  );

  Uri posterRedirect(PosterAccess access, Uri source, String location) {
    if (location.length > 1024 || !_posterLocation.hasMatch(location)) {
      throw NetworkRefusal.redirectDisabled;
    }
    try {
      final target = source.resolve(location);
      if (source.scheme == 'https' && target.scheme == 'http') {
        throw NetworkRefusal.redirectDowngrade;
      }
      if (access.containsCredential(location) ||
          access.containsCredential(target.toString())) {
        throw NetworkRefusal.privateReference;
      }
      if (allowsPoster(access, target)) return target;
    } on FormatException {
      // Never retain the parser's diagnostic or the Location.
    }
    throw NetworkRefusal.redirectDisabled;
  }

  /// Callers validate the stored reference and check for provider echoes.
  /// External images use a distinct, pinned transport with no redirects.
  NetworkRequest artwork(Uri source, Uri target) {
    if (!allows(source) ||
        !allows(target) ||
        target.hasQuery ||
        target.authority.contains('@') ||
        !_staticImage.hasMatch(target.path)) {
      throw NetworkFailure.refused;
    }
    if (allowsForwarding(source, target))
      return NetworkRequest(target, allowRedirects: false);
    if (!allowsPublicArtwork(target)) throw NetworkFailure.refused;
    return NetworkRequest.anonymousArtwork(target);
  }

  bool allowsPublicArtwork(Uri target) =>
      allows(target) &&
      target.scheme == 'https' &&
      target.port == 443 &&
      !target.hasQuery &&
      !target.authority.contains('@') &&
      _publicImageHost(target.host) &&
      _staticImage.hasMatch(target.path);

  static bool _publicImageHost(String host) =>
      _hostCandidate(host) && RegExp(r'\.[a-z]{2,63}$').hasMatch(host);

  static final _staticImage = RegExp(
    r'^/(?:[a-zA-Z0-9_-]+/)*[a-zA-Z0-9_.-]+\.(?:png|jpe?g|webp|gif|avif)$',
    caseSensitive: false,
  );

  /// Shape only. Media transport must also check the active tune, credentials,
  /// and connect directly to a validated public address. Normal grants persist
  /// only for the original provider. HTTP never follows an HTTPS request.
  /// Only an interactive stream may delegate anonymous media from
  /// an explicitly approved HTTP provider to an HTTP playback endpoint.
  /// This check never adds the endpoint to the set of consented origins.
  bool isMediaCandidate(
    Uri source,
    Uri target, {
    bool interactivePlayback = false,
  }) =>
      allows(source) &&
      (allows(target) ||
          (interactivePlayback &&
              source.scheme == 'http' &&
              target.scheme == 'http' &&
              _valid(target))) &&
      target.origin != source.origin &&
      !target.authority.contains('@') &&
      !target.hasQuery &&
      (source.scheme != 'https' || target.scheme == 'https') &&
      target.path.length > 1 &&
      RegExp(r'^/[a-zA-Z0-9._~/-]+$').hasMatch(target.path) &&
      !target.path.contains('//') &&
      _hostCandidate(target.host);

  static bool _hostCandidate(String host) =>
      host.length <= 253 &&
      host.contains('.') &&
      !RegExp(
        r'(?:^|\.)(?:localhost|local|home|internal|lan|onion|invalid|test|example)$',
      ).hasMatch(host) &&
      host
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

/// Only globally routable unicast addresses. Reject mixed answers, mapped
/// addresses, transition technologies and special-purpose allocations.
bool publicNetworkAddress(List<int> bytes) {
  if (bytes.length != 4 && bytes.length != 16) return false;
  final a = bytes[0], b = bytes[1], c = bytes[2];
  if (bytes.length == 16) {
    return a >= 32 &&
        a < 64 &&
        !(a == 32 &&
            (b == 2 || (b == 1 && (c < 2 || (c == 13 && bytes[3] == 184))))) &&
        !(a == 63 && (b & 240) == 240);
  }
  return a != 0 &&
      a != 10 &&
      a != 127 &&
      a < 224 &&
      !(a == 100 && b >= 64 && b <= 127) &&
      !(a == 169 && b == 254) &&
      !(a == 172 && b >= 16 && b <= 31) &&
      !(a == 192 &&
          (b == 168 ||
              (b == 0 && (c == 0 || c == 2)) ||
              (b == 88 && c == 99))) &&
      !(a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) &&
      !(a == 203 && b == 0 && c == 113);
}
