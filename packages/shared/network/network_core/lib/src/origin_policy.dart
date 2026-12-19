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

  // A numeric candidate must never fall through to the OS name resolver.
  // Dart's IPv4 parser requires four decimal octets without leading zeroes.
  static final _numericHost = RegExp(
    r'^(?:0x[0-9a-f]+|[0-9]+)(?:\.(?:0x[0-9a-f]+|[0-9]+))*\.?$',
    caseSensitive: false,
  );

  /// Return address bytes for a poster literal, or null for a named host.
  /// Zone identifiers are never valid on an external image URL.
  static List<int>? posterAddress(String host) {
    try {
      if (host.contains(':')) {
        if (host.contains('%')) throw NetworkRefusal.invalidLiteral;
        return Uri.parseIPv6Address(host);
      }
      if (!_numericHost.hasMatch(host)) return null;
      return Uri.parseIPv4Address(host);
    } on FormatException {
      throw NetworkRefusal.invalidLiteral;
    }
  }

  // IPv4-mapped provider addresses refer to the same endpoint as their
  // IPv4 counterpart. A mapped address is never itself a public target.
  static bool _sameAddress(List<int> provider, List<int> target) {
    final mapped =
        provider.length == 16 &&
        provider.take(10).every((byte) => byte == 0) &&
        provider[10] == 255 &&
        provider[11] == 255;
    final bytes = mapped ? provider.sublist(12) : provider;
    return bytes.length == target.length &&
        bytes.indexed.every((e) => target[e.$1] == e.$2);
  }

  bool allowsPoster(PosterAccess access, Uri target) =>
      posterRefusal(access, target) == null;

  /// Only pinned, anonymous poster GETs qualify for this exception.
  NetworkRefusal? posterRefusal(PosterAccess access, Uri target) {
    final provider = access.provider;
    if (target.port <= 0 || target.port > 65535) {
      return NetworkRefusal.posterPort;
    }
    if (!allows(provider) ||
        !_valid(target) ||
        target.hasQuery ||
        target.authority.contains('@') ||
        !_posterImage.hasMatch(target.path) ||
        !access.publicReference(target.toString())) {
      return NetworkRefusal.posterOrigin;
    }
    final List<int>? literal;
    try {
      literal = posterAddress(target.host);
    } on NetworkRefusal catch (failure) {
      return failure;
    }
    if (literal != null && !publicNetworkAddress(literal)) {
      return NetworkRefusal.restrictedLiteral;
    }
    if (target.host == provider.host) {
      if (target.origin == provider.origin ||
          (provider.scheme == 'http' &&
              target.scheme == 'https' &&
              target.port == 443))
        return null;
      return NetworkRefusal.providerMismatch;
    }
    // Alternate spellings must never turn a provider origin into an external
    // artwork exception. An ambiguous provider address cannot grant access.
    if (provider.host == '${target.host}.') {
      return NetworkRefusal.providerMismatch;
    }
    if (literal != null) {
      try {
        final original = posterAddress(provider.host);
        if (original != null && _sameAddress(original, literal)) {
          return NetworkRefusal.providerMismatch;
        }
      } on NetworkRefusal {
        return NetworkRefusal.providerMismatch;
      }
    } else if (!_publicImageHost(target.host)) {
      return NetworkRefusal.posterOrigin;
    }
    return target.port == (target.scheme == 'http' ? 80 : 443)
        ? null
        : NetworkRefusal.posterPort;
  }

  // Check the raw spelling before Uri.resolve can normalise an ambiguous
  // authority, backslash, escape, empty user info or malformed port away.
  // Match ListingRow.publicPoster without accepting traversal or arbitrary
  // escapes. Only a parenthesised year may follow the static file name.
  static const _directory = r'(?:[a-z0-9_-]|%20)+(?:\.(?:[a-z0-9_-]|%20)+)*/';
  static const _file = r'(?:[a-z0-9_.-]|%20)+(?:%20\([0-9]{4}\))?';
  static final _posterLocation = RegExp(
    r'^(?:(?:https?:)?//(?:[a-z0-9.-]+|\[[0-9a-f:.]{2,45}\])(?::[0-9]{1,5})?/|/?)'
    '(?:$_directory|'
    r'\./)*'
    '$_file'
    r'\.[a-z0-9]+$',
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
      final failure = posterRefusal(access, target);
      if (failure == null) return target;
      throw switch (failure) {
        NetworkRefusal.invalidLiteral => NetworkRefusal.redirectInvalidLiteral,
        NetworkRefusal.restrictedLiteral =>
          NetworkRefusal.redirectRestrictedLiteral,
        NetworkRefusal.posterPort => NetworkRefusal.redirectPosterPort,
        NetworkRefusal.providerMismatch =>
          NetworkRefusal.redirectProviderMismatch,
        _ => NetworkRefusal.redirectDisabled,
      };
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

  // Additional formats and escapes are exclusive to anonymous posters.
  static final _posterImage = RegExp(
    '^/(?:$_directory)*$_file'
    r'\.(?:png|jpe?g|jpgv|jpe|jfif|bmp|webp|gif|avif)$',
    caseSensitive: false,
  );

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
      _mediaHost(target.host, interactivePlayback && target.scheme == 'https');

  static bool _mediaHost(String host, bool allowIPv6) {
    try {
      final literal = posterAddress(host);
      if (literal == null) return _hostCandidate(host);
      return (allowIPv6 || literal.length == 4) &&
          publicNetworkAddress(literal);
    } on NetworkRefusal {
      return false;
    }
  }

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
