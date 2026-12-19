import 'dart:async';

import 'model.dart';
import 'origin_policy.dart';

abstract interface class NetworkCall {
  Future<NetworkResponse> get response;

  /// Present only when a specific reason for [NetworkFailure.refused] is known.
  NetworkRefusal? get refusal;

  /// Cancels header waits, retry delays and an in-flight response stream.
  void cancel();
}

abstract interface class NetworkClient {
  NetworkCall send(NetworkRequest request);
  void close();
}

/// One hop only. Implementations must disable implicit redirects and retries,
/// validate TLS, enforce connect/read limits and abort on cancellation.
abstract interface class NetworkTransport {
  Future<NetworkResponse> dispatch(NetworkRequest request, Future<void> abort);
  void close();
}

/// Shared orchestration for production and test transports. All attempts,
/// redirects, backoff and streaming share a single wall-clock budget.
final class ScopedNetworkClient implements NetworkClient {
  ScopedNetworkClient(this._transport, this._policy, this._limits);
  final NetworkTransport _transport;
  final OriginPolicy _policy;
  final NetworkLimits _limits;
  final _calls = <_Call>{};
  bool _closed = false;

  @override
  NetworkCall send(NetworkRequest request) {
    final call = _Call(this);
    if (_closed) {
      call.fail(NetworkFailure.closed);
    } else {
      _calls.add(call);
      call.start(request);
    }
    return call;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    for (final call in _calls.toList()) {
      call.fail(NetworkFailure.closed);
    }
    _transport.close();
  }
}

final class _Deferred implements DeferredRedirect {
  _Deferred(
    this._client,
    this._original,
    this._target,
    this._hops,
    this._clock,
    this.until,
  );
  final ScopedNetworkClient _client;
  final Uri _original, _target;
  final int _hops;
  final DateTime Function() _clock;
  @override
  final DateTime until;
  bool _used = false;
}

class _Call implements NetworkCall {
  _Call(this.client);
  final ScopedNetworkClient client;
  final _response = Completer<NetworkResponse>();
  NetworkLimits get limits => client._limits;
  Timer? _deadline, _backoff;
  Completer<void>? _abort;
  StreamController<List<int>>? _body;
  StreamSubscription<List<int>>? _subscription;
  bool _finished = false;
  int _retries = 0;
  int _redirects = 0;
  late final Uri _original;
  Set<Uri>? _posterVisits;

  @override
  Future<NetworkResponse> get response => _response.future;

  @override
  NetworkRefusal? refusal;

  @override
  void cancel() => fail(NetworkFailure.cancelled);

  void start(NetworkRequest request) {
    _original = request.uri;
    _deadline = Timer(limits.budget, () => fail(NetworkFailure.timeout));
    unawaited(_attempt(request));
  }

  void _stopHop() {
    _abort?.complete();
    _abort = null;
  }

  void _finish({bool abort = true}) {
    if (_finished) return;
    _finished = true;
    client._calls.remove(this);
    _deadline?.cancel();
    _backoff?.cancel();
    if (abort) {
      _stopHop();
      _subscription?.cancel().ignore();
    }
    _subscription = null;
    _abort = null;
    unawaited(_body?.close());
  }

  void fail(NetworkFailure reason) {
    if (_finished) return;
    if (!_response.isCompleted) {
      _response.completeError(reason);
    } else {
      _body!.addError(reason);
    }
    _finish();
  }

  bool _retry(NetworkRequest request) {
    if (!request.allowRetries || !request.safe || _retries >= limits.maxRetries)
      return false;
    _stopHop();
    _backoff = Timer(limits.delayFor(_retries++), () => _attempt(request));
    return true;
  }

  Future<void> _attempt(NetworkRequest request) async {
    if (_finished) return;
    try {
      // A resumed import presents the freshly constructed original request
      // solely for validation. Never send it again to rediscover the target.
      if (request.resume case final token?) {
        if (token is! _Deferred || token._used) throw NetworkFailure.refused;
        token._used = true;
        if (!identical(client, token._client) ||
            request.uri != token._original ||
            request.method != NetworkMethod.get ||
            request.headers.isNotEmpty ||
            !request.allowRedirects ||
            request.callerRetryClock == null ||
            token._clock().toUtc().isBefore(token.until) ||
            !client._policy.allowsForwarding(request.uri, token._target)) {
          throw NetworkFailure.refused;
        }
        _redirects = token._hops;
        request = NetworkRequest(token._target, callerRetryClock: token._clock);
      }
      final poster = request.poster;
      if (poster != null) {
        if (!poster.active()) throw NetworkFailure.cancelled;
        if (poster.containsCredential(request.uri.toString())) {
          throw NetworkRefusal.privateReference;
        }
        final reason = client._policy.posterRefusal(poster, request.uri);
        if (reason != null) throw reason;
        _posterVisits ??= {request.uri};
      } else if (!client._policy.allows(request.uri) ||
          request.publicArtwork &&
              !client._policy.allowsPublicArtwork(request.uri)) {
        throw NetworkFailure.refused;
      }
      final abort = _abort = Completer<void>();
      final reply = await client._transport.dispatch(request, abort.future);
      if (_finished) return;
      // The poster loader must see the service's request to wait before
      // following a redirect, retrying this hop or selecting a rendition.
      if (poster != null &&
          (reply.status == 429 || reply.headers['retry-after'].isNotEmpty)) {
        return _expose(reply);
      }
      if (const {301, 302, 303, 307, 308}.contains(reply.status)) {
        final locations = reply.headers['location'];
        if (poster != null) {
          _stopHop();
          if (locations.length != 1 || locations.single.contains(',')) {
            throw NetworkRefusal.redirectAmbiguous;
          }
          if (++_redirects > 2 || _redirects > limits.maxRedirects) {
            throw NetworkRefusal.redirectLimit;
          }
          final target = client._policy.posterRedirect(
            poster,
            request.uri,
            locations.single,
          );
          if (!_posterVisits!.add(target)) throw NetworkRefusal.redirectLoop;
          return await _attempt(
            NetworkRequest.anonymousArtwork(target, poster: poster),
          );
        }
        if (!request.allowRedirects) throw NetworkRefusal.redirectDisabled;
        if (!request.safe ||
            locations.length != 1 ||
            ++_redirects > limits.maxRedirects) {
          throw NetworkFailure.refused;
        }
        final target = client._policy.redirect(request.uri, locations.single);
        // Validate every hop before offering a deferred retry. A blocked
        // redirect must never become a retryable response.
        if (request.callerRetryClock case final clock?) {
          final now = clock().toUtc();
          final until = reply.headers.retryAfter(now);
          if (until != null && until.isAfter(now)) {
            if (request.method != NetworkMethod.get ||
                request.headers.isNotEmpty)
              throw NetworkFailure.refused;
            // Release the transport during the wait. Neither the Location
            // nor the response body is needed outside the checked client.
            _response.complete(
              NetworkResponse(
                reply.status,
                NetworkHeaders({}),
                const Stream.empty(),
                deferred: _Deferred(
                  client,
                  _original,
                  target,
                  _redirects,
                  clock,
                  until,
                ),
              ),
            );
            _finish();
            return;
          }
        }
        _stopHop();
        return await _attempt(
          NetworkRequest(
            target,
            method: request.method,
            callerRetryClock: request.callerRetryClock,
            headers: request.headers,
          ),
        );
      }
      if (const {408, 429, 500, 502, 503, 504}.contains(reply.status) &&
          _retry(request))
        return;
      _expose(reply);
    } catch (error) {
      if (_finished) return;
      if (error is NetworkRefusal) {
        refusal = error;
        fail(NetworkFailure.refused);
        return;
      }
      if ((error == NetworkFailure.offline ||
              error == NetworkFailure.timeout) &&
          _retry(request))
        return;
      fail(error is NetworkFailure ? error : NetworkFailure.invalidResponse);
    }
  }

  // No retry path exists once headers have been published. Pause upstream
  // until the consumer listens and propagate subsequent backpressure.
  void _expose(NetworkResponse reply) {
    final output = _body = StreamController<List<int>>(
      onListen: () => _subscription?.resume(),
      onPause: () => _subscription?.pause(),
      onResume: () => _subscription?.resume(),
      onCancel: () => _finish(),
    );
    _subscription = reply.bytes.listen(
      output.add,
      onError: (Object error) =>
          fail(error is NetworkFailure ? error : NetworkFailure.interrupted),
      onDone: () => _finish(abort: false),
      cancelOnError: true,
    )..pause();
    _response.complete(
      NetworkResponse(reply.status, reply.headers, output.stream),
    );
  }
}
