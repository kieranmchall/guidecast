import 'dart:collection';
import 'dart:math' as math;

enum NetworkMethod { get, head, post }

/// Never attach a source exception, URL or response payload to these errors.
enum NetworkFailure implements Exception {
  refused,
  tls,
  offline,
  timeout,
  cancelled,
  closed,
  interrupted,
  invalidResponse,
}

/// Optional, redacted detail for a refused call. A one-hop transport can
/// throw this instead of discarding the cause of a blocked connection.
enum NetworkRefusal implements Exception {
  redirectDisabled,
  redirectLoop,
  redirectLimit,
  redirectDowngrade,
  redirectAmbiguous,
  privateReference,
  noAddress,
  nonPublicAddress,
  posterOrigin,
  invalidLiteral,
  restrictedLiteral,
  posterPort,
  providerMismatch,
  redirectInvalidLiteral,
  redirectRestrictedLiteral,
  redirectPosterPort,
  redirectProviderMismatch,
}

/// Immutable, case-insensitive and multi-valued. Only inspect the named values
/// you need. The container itself has no payload-bearing string representation.
final class NetworkHeaders {
  NetworkHeaders(Map<String, List<String>> values) {
    // Do not silently drop a second Location with different capitalisation.
    final merged = <String, List<String>>{};
    for (final entry in values.entries) {
      (merged[entry.key.toLowerCase()] ??= []).addAll(entry.value);
    }
    _values = merged.map(
      (key, value) => MapEntry(key, List.unmodifiable(value)),
    );
  }

  late final Map<String, List<String>> _values;
  List<String> operator [](String key) =>
      _values[key.toLowerCase()] ?? const [];
}

/// Only the catalogue can check the current listing and detect login echoes.
/// No grants are added to the session, even for the duration of a download.
final class PosterAccess {
  const PosterAccess({
    required this.provider,
    required this.active,
    required this.publicReference,
    required this.containsCredential,
  });

  final Uri provider;
  final bool Function() active;
  final bool Function(String) publicReference;
  final bool Function(String) containsCredential;
}

final class NetworkRequest {
  NetworkRequest(
    this.uri, {
    this.method = NetworkMethod.get,
    this.allowRedirects = true,
    Map<String, String> headers = const {},
    List<int>? body,
  }) : publicArtwork = false,
       poster = null,
       headers = RequestHeaders(headers),
       body = body == null ? null : List.unmodifiable(body) {
    if (method != NetworkMethod.post && body != null)
      throw NetworkFailure.refused;
    for (final entry in headers.entries) {
      // Routing and framing must be determined by the checked URI and adapter.
      if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(entry.key) ||
          const {
            'host',
            'connection',
            'content-length',
            'transfer-encoding',
            'proxy-authorization',
            'upgrade',
          }.contains(entry.key.toLowerCase()) ||
          entry.value.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
        throw NetworkFailure.refused;
      }
    }
  }

  /// No way to attach a body, provider headers, cookies or general redirects.
  NetworkRequest.anonymousArtwork(this.uri, {this.poster})
    : publicArtwork = true,
      method = NetworkMethod.get,
      allowRedirects = false,
      headers = RequestHeaders(const {}),
      body = null;

  final bool publicArtwork;
  final PosterAccess? poster;
  final Uri uri;
  final NetworkMethod method;
  final bool allowRedirects;
  final RequestHeaders headers;
  final List<int>? body;

  bool get safe => method == NetworkMethod.get || method == NetworkMethod.head;

  @override
  String toString() => 'NetworkRequest(${method.name})';
}

final class NetworkResponse {
  const NetworkResponse(this.status, this.headers, this.bytes);
  final int status;
  final NetworkHeaders headers;

  /// A single subscription. Consume it or cancel the originating call.
  final Stream<List<int>> bytes;

  @override
  String toString() => 'NetworkResponse($status)';
}

final class NetworkLimits {
  NetworkLimits({
    this.connect = const Duration(seconds: 8),
    this.read = const Duration(seconds: 20),
    this.budget = const Duration(minutes: 5),
    this.maxRetries = 2,
    this.maxRedirects = 5,
    this.initialDelay = const Duration(milliseconds: 250),
    this.delayCap = const Duration(seconds: 2),
  }) {
    if ([
          connect,
          read,
          budget,
          initialDelay,
          delayCap,
        ].any((v) => v < const Duration(milliseconds: 1)) ||
        maxRetries < 0 ||
        maxRetries > 10 ||
        maxRedirects < 0 ||
        maxRedirects > 10) {
      throw ArgumentError('Invalid network limits');
    }
  }

  final Duration connect, read, budget, initialDelay, delayCap;
  final int maxRetries, maxRedirects;

  Duration delayFor(int retry) => Duration(
    microseconds: math.min(
      delayCap.inMicroseconds,
      initialDelay.inMicroseconds * (1 << retry),
    ),
  );
}

/// Single-valued outbound headers, copied before any asynchronous work.
final class RequestHeaders extends UnmodifiableMapView<String, String> {
  RequestHeaders(Map<String, String> input)
    : super({
        for (final entry in input.entries) entry.key.toLowerCase(): entry.value,
      });

  @override
  String toString() => 'RequestHeaders(redacted)';
}
