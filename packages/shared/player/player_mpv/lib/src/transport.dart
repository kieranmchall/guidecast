import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:network_core/network_core.dart';
import 'package:player_core/player_core.dart';

import 'destination.dart';
import 'unsupported.dart';

part 'input_problem.dart';

/// Only fixed categories may leave the transport, never response data.
enum MediaStage { connection, headers, response, stream }

/// Facts about the refused target, never an address or a new permission.
enum RedirectDetail {
  providerHostChange,
  providerPortChange,
  providerSchemeChange,
  onwardRedirect,
  unsafeReference,
}

/// Fixed reasons only. No origin, credentials, HTTP values or exception text.
enum MediaRefusal {
  localPolicy,
  tls,
  missingRedirect,
  emptyRedirect,
  invalidRedirect,
  crossOrigin,
  sameOriginPolicy,
  redirectLimit,
  backoff,
  rateLimit,
  restricted,
}

const mediaTimeout = Duration(seconds: 15);
const _manifestLimit = 1024 * 1024;

typedef _Page = ({
  int sequence,
  List<Uri> segments,
  bool end,
  Duration refresh,
});

/// A per-tune, non-Dio media transport. No cookies, automatic redirects,
/// certificate overrides or forwarded provider headers.
final class MediaInput {
  MediaInput(
    this.policy,
    MediaSource source, {
    required MediaKind kind,
    required bool useEnvironmentProxy,
  }) : _source = source,
       _interactive =
           !useEnvironmentProxy &&
           source.permitsHandoff != null &&
           switch (kind) {
             MediaKind.live =>
               source.format == StreamFormat.hls ||
                   source.format == StreamFormat.transportStream,
             MediaKind.onDemand =>
               source.format == StreamFormat.mp4 ||
                   source.format == StreamFormat.mkv,
           } {
    _client = HttpClient()
      ..autoUncompress = false
      ..connectionTimeout = mediaTimeout;
    // Only the trusted Cloud smoke opts into Dart's managed environment
    // routing. The app keeps its direct-only media policy.
    if (!useEnvironmentProxy) _client.findProxy = (_) => 'DIRECT';
  }

  final OriginPolicy policy;
  final bool _interactive;
  bool get _interactiveFile =>
      _interactive &&
      (source.format == StreamFormat.mp4 || source.format == StreamFormat.mkv);
  String? _mediaOrigin;
  // A replacement is usable for one range only, never as a new trust root.
  String? _rangeOrigin;
  String? _strongTag;
  // RFC 9110 section 8.8.3 permits obs-text octets in opaque tags.
  static final _strongValidator = RegExp(r'^"[\x21\x23-\x7e\x80-\xff]*"$');
  bool _openedDirect = false;
  InputOperation _request = InputOperation.open;
  InputCause? _cause;
  HttpClient? _mediaClient;

  bool _mediaShape(Uri uri) => policy.isMediaCandidate(
    source.uri,
    uri,
    interactivePlayback: _interactive,
  );

  bool _candidate(Uri uri) =>
      _mediaShape(uri) && source.permitsHandoff?.call(uri) == true;

  bool _delegated(Uri uri) =>
      _mediaOrigin != null &&
      uri.hasAuthority &&
      uri.origin == (_rangeOrigin ?? _mediaOrigin) &&
      _candidate(uri);

  MediaRefusal refusal = MediaRefusal.localPolicy;
  // Keep ordinary media and unattended failures unchanged. Only fixed
  // categories leave the adapter. No response or destination is exposed.
  PlayerFailure get refusalFailure {
    if (!_interactive) return PlayerFailure.refused;
    return switch (refusal) {
      MediaRefusal.rateLimit ||
      MediaRefusal.backoff => PlayerFailure.providerLimit,
      MediaRefusal.restricted || MediaRefusal.tls => PlayerFailure.refused,
      MediaRefusal.localPolicy when _mediaOrigin == null =>
        PlayerFailure.refused,
      _ => PlayerFailure.redirectBlocked,
    };
  }

  UnsupportedOperation _operation = UnsupportedOperation.open;
  UnsupportedMedia? unsupported;

  Never _unsupported(UnsupportedCause cause) {
    unsupported = UnsupportedMedia(source.format, _operation, cause);
    throw PlayerFailure.unsupported;
  }

  Never _refuse(MediaRefusal reason) {
    refusal = reason;
    throw PlayerFailure.refused;
  }

  // Check before URI resolution removes dot segments and decodes escapes.
  bool _unsafeReference(String value) =>
      value.contains(RegExp(r'[%?#@\\\x00-\x20\x7f]')) ||
      value.startsWith('//') ||
      value.contains(RegExp(r'(^|/)\.{1,2}(/|$)'));

  Uri _redirect(
    Uri from,
    String location,
    bool root, {
    required bool directRange,
    required bool directRefresh,
  }) {
    if (location.trim().isEmpty) _refuse(MediaRefusal.emptyRedirect);
    refusal = MediaRefusal.invalidRedirect;
    if (location.contains(RegExp(r'%(?![0-9a-fA-F]{2})')) ||
        location.contains(r'\') ||
        location.contains(RegExp(r'[\x00-\x20\x7f]'))) {
      throw PlayerFailure.refused;
    }
    final next = from.resolve(location);
    if (!next.hasAuthority ||
        next.host.isEmpty ||
        !{'http', 'https'}.contains(next.scheme) ||
        next.port < 1 ||
        next.port > 65535)
      throw PlayerFailure.refused;
    refusal = from.origin == next.origin
        ? MediaRefusal.sameOriginPolicy
        : MediaRefusal.crossOrigin;
    if (_unsafeReference(location)) {
      redirectDetail = RedirectDetail.unsafeReference;
      throw PlayerFailure.refused;
    }
    // A fresh range grant permits the exact target only.
    if (_rangeOrigin != null &&
        from.origin == _rangeOrigin &&
        next.origin == _rangeOrigin)
      throw PlayerFailure.refused;
    if (policy.allowsForwarding(source.uri, from)) {
      if (policy.allowsForwarding(from, next)) return next;
      final bound = _mediaOrigin;
      if (root && bound == null && _candidate(next)) {
        // Retain the first media origin as the constraint for later
        // replacements even if the provider served the opening bytes.
        _mediaOrigin = next.origin;
      } else if (directRange && bound != null && next.origin != bound) {
        final original = Uri.parse(bound);
        // A port change is a new endpoint. Only TLS plus a strong opening
        // validator can qualify. Check the returned range and tag before use.
        final changedPort = next.port != original.port;
        if (next.scheme == original.scheme &&
            (!changedPort ||
                (next.scheme == 'https' &&
                    next.port >= 1024 &&
                    _strongTag != null)) &&
            _candidate(next)) {
          _rangeOrigin = next.origin;
        }
      }
      if (root && _mediaClient == null && _delegated(next)) {
        _mediaClient = HttpClient()
          ..findProxy = ((_) => 'DIRECT')
          ..autoUncompress = false
          ..connectionTimeout = mediaTimeout
          ..connectionFactory = (uri, proxy, port) {
            if (_closed || proxy != null || !_delegated(uri))
              throw PlayerFailure.refused;
            return connectMedia(uri, () => !_closed && _delegated(uri));
          };
      }
      if (!root) throw PlayerFailure.refused;
    }
    if (_delegated(next)) return next;
    // Diagnose only after rejection. The session stays bound to the original
    // origin and no lookup or connection is attempted for the refused target.
    final literal = InternetAddress.tryParse(next.host);
    if (literal != null && !publicMediaAddress(literal)) {
      _cause = InputCause.address;
    }
    // A target can look public but still echo a login. Only the source
    // knows that veto. Never include the rejected value in diagnostics.
    final eligible = _interactive && _candidate(next);
    if (_interactive && !eligible && _mediaShape(next)) {
      _cause ??= InputCause.unsafe;
    }
    final origin = _mediaOrigin;
    if (delegatedResponse && next.origin != from.origin) {
      // A temporary range host cannot redirect back to the opening host.
      redirectDetail = RedirectDetail.onwardRedirect;
    } else if (!delegatedResponse && origin != null && next.origin != origin) {
      final bound = Uri.parse(origin);
      redirectDetail = next.host != bound.host
          ? RedirectDetail.providerHostChange
          : next.scheme != bound.scheme
          ? RedirectDetail.providerSchemeChange
          : RedirectDetail.providerPortChange;
      // Keep the verifier's host-first detail. For the interactive viewer,
      // identify what ruled out an otherwise possible host replacement.
      if (_interactive) {
        if (next.scheme != bound.scheme) {
          _cause ??= InputCause.schemeChange;
        } else if (next.port != bound.port) {
          _cause ??= InputCause.portChange;
        }
      }
      // Never follow or look up the refused destination. A fresh tune may
      // ask the original provider again, with its own validation and pin.
      if (directRefresh &&
          _interactive &&
          next.host != bound.host &&
          next.scheme == bound.scheme &&
          next.port == bound.port &&
          eligible) {
        if (literal == null || publicMediaAddress(literal)) {
          liveRefresh = LiveRefreshFailure.providerHostChanged;
        }
      }
    }
    throw PlayerFailure.refused;
  }

  MediaSource? _source;
  MediaSource get source => _source ?? (throw PlayerFailure.cancelled);
  Completer<void>? _refresh;
  late final HttpClient _client;
  bool _closed = false;
  RedirectDetail? redirectDetail;
  LiveRefreshFailure? liveRefresh;
  bool delegatedResponse = false;
  MediaStage stage = MediaStage.connection;
  int length = -1;
  int? _remaining;
  StreamIterator<List<int>>? _iterator;

  void close() {
    _closed = true;
    _source = null;
    _refresh?.complete();
    _mediaClient?.close(force: true);
    _client.close(force: true);
    unawaited(_iterator?.cancel().catchError((Object _) {}));
    _iterator = null;
  }

  // Open-ended reads must cover exactly the requested suffix. A chunked
  // response can omit Content-Length, but not the complete representation size.
  int _rangeLength(HttpClientResponse response, int offset) {
    final range = response.headers
        .value(HttpHeaders.contentRangeHeader)
        ?.toLowerCase();
    final total = range == null
        ? null
        : int.tryParse(range.substring(range.lastIndexOf('/') + 1));
    if (total == null ||
        total <= offset ||
        (length > 0 && total != length) ||
        range != 'bytes $offset-${total - 1}/$total' ||
        (response.contentLength != -1 &&
            response.contentLength != total - offset)) {
      throw PlayerFailure.transport;
    }
    return total;
  }

  Future<({Uri uri, HttpClientResponse response})> _get(
    Uri start, {
    int offset = 0,
    bool playlistRefresh = false,
  }) async {
    final fileRange = _interactiveFile && length > 0;
    _request = fileRange
        ? InputOperation.range
        : start != source.uri
        ? InputOperation.segment
        : playlistRefresh
        ? InputOperation.refresh
        : InputOperation.open;
    if (_interactiveFile && _mediaOrigin != null) {
      // The previous response has been cancelled. Discard the pin and any
      // pooled connection before asking the provider for the next range.
      _rangeOrigin = null;
      _mediaClient?.close(force: true);
      _mediaClient = null;
    }
    var uri = start;
    for (var hop = 0; hop <= 5; hop++) {
      if (_closed) throw PlayerFailure.cancelled;
      redirectDetail = null;
      _cause = null;
      stage = MediaStage.connection;
      refusal = MediaRefusal.localPolicy;
      final client = policy.allowsForwarding(source.uri, uri)
          ? _client
          : _delegated(uri)
          ? _mediaClient!
          : throw PlayerFailure.refused;
      delegatedResponse = identical(client, _mediaClient);
      final request = await client.getUrl(uri).timeout(mediaTimeout);
      if (_closed) {
        request.abort();
        throw PlayerFailure.cancelled;
      }
      // A seek can reuse a media connection after access has changed.
      if (_interactiveFile &&
          uri.origin != source.uri.origin &&
          !_delegated(uri)) {
        request.abort();
        throw PlayerFailure.refused;
      }
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      // Ask the validated media host for the entire file as a range on
      // the same GET. This needs no second stream or speculative probe.
      final ranged =
          offset > 0 ||
          fileRange ||
          (_interactiveFile && uri.origin != source.uri.origin);
      if (ranged)
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
      stage = MediaStage.headers;
      final response = await request.close().timeout(mediaTimeout);
      stage = MediaStage.response;
      final status = response.statusCode;
      // A delegated endpoint has never seen the login. Its rejection
      // cannot establish that the provider credentials are invalid.
      if (_interactiveFile) {
        if (status == 401 && uri.origin == source.uri.origin) {
          throw PlayerFailure.authentication;
        }
      } else if (status == 401 || status == 403) {
        if (delegatedResponse || (_interactive && status == 403)) {
          _refuse(MediaRefusal.restricted);
        }
        throw PlayerFailure.authentication;
      }
      // Explicit backoff takes precedence over a redirect or format fallback.
      if (status >= 300 &&
          response.headers[HttpHeaders.retryAfterHeader] != null) {
        _refuse(MediaRefusal.backoff);
      }
      if (status == 429 || status == 509) {
        _refuse(MediaRefusal.rateLimit);
      }
      if ([301, 302, 303, 307, 308].contains(status)) {
        final locations = response.headers[HttpHeaders.locationHeader];
        await response.listen(null).cancel();
        if (locations == null) _refuse(MediaRefusal.missingRedirect);
        if (locations.length != 1) _refuse(MediaRefusal.invalidRedirect);
        if (hop == 5) _refuse(MediaRefusal.redirectLimit);
        try {
          uri = _redirect(
            uri,
            locations.single,
            start == source.uri &&
                (!fileRange || hop == 0 || _mediaOrigin != null),
            directRange:
                fileRange &&
                hop == 0 &&
                uri == source.uri &&
                (offset > 0 ||
                    (_strongTag != null &&
                        _mediaOrigin?.startsWith('https:') == true)),
            directRefresh: playlistRefresh && hop == 0 && uri == source.uri,
          );
        } catch (_) {
          throw PlayerFailure.refused;
        }
        continue;
      }
      if (status == 404 || status == 410) _cause = InputCause.unavailable;
      if (status >= 500) _cause = InputCause.server;
      if (_interactiveFile && status >= 400) {
        // A 408 is a timed-out request. An explicit Retry-After was handled
        // above and must never be turned into a retryable interruption.
        if (status == HttpStatus.requestTimeout)
          _cause = InputCause.interrupted;
        if (status == 416 && fileRange) _cause = InputCause.unsatisfiedRange;
        // Remaining client errors are refusals, never retryable 5xx errors.
        if (status < 500) _cause ??= InputCause.denied;
        if (status == 415) throw PlayerFailure.unsupported;
        throw PlayerFailure.serverRejected;
      }
      if (start == source.uri &&
          (source.format == StreamFormat.hls ||
              source.format == StreamFormat.transportStream) &&
          (status == 404 || status == 415)) {
        _unsupported(
          status == 404 ? UnsupportedCause.missing : UnsupportedCause.mediaType,
        );
      }
      // A segment can age out of a live playlist before the reader gets it.
      // Reopen the playlist under the session's bounded retry budget.
      if (source.format == StreamFormat.hls &&
          start != source.uri &&
          status == 404) {
        throw PlayerFailure.transport;
      }
      if (status >= 400 && status < 500 && status != 408) {
        _refuse(MediaRefusal.restricted);
      }
      if (ranged) {
        _cause = InputCause.range;
        final encoding = response.headers.value(
          HttpHeaders.contentEncodingHeader,
        );
        if (encoding != null && encoding.toLowerCase() != 'identity') {
          throw PlayerFailure.transport;
        }
      }
      if (ranged && status == HttpStatus.partialContent) {
        length = _rangeLength(response, offset);
      } else if (offset != 0 ||
          (fileRange && _rangeOrigin != null) ||
          status != HttpStatus.ok ||
          (ranged &&
              response.headers[HttpHeaders.contentRangeHeader] != null) ||
          (length > 0 && response.contentLength != length)) {
        throw PlayerFailure.transport;
      }
      if (_interactiveFile && uri.origin != source.uri.origin) {
        if (!_delegated(uri)) throw PlayerFailure.refused;
        // Never forward a representation validator to another host.
        if ((_rangeOrigin != null || _openedDirect) && _strongTag != null) {
          final tags = response.headers[HttpHeaders.etagHeader];
          if (tags == null || tags.length != 1 || tags.single != _strongTag) {
            _cause = tags == null
                ? InputCause.missingValidator
                : InputCause.representation;
            throw PlayerFailure.transport;
          }
        }
      }
      _cause = null;
      _remaining = status == HttpStatus.partialContent ? length - offset : null;
      stage = MediaStage.stream;
      return (uri: uri, response: response);
    }
    throw PlayerFailure.refused;
  }

  // Only count the final successful response, never a proposed redirect.
  bool delegatedOpen = false;

  Future<void> start() async {
    if (source.format == StreamFormat.hls) {
      final page = await _page();
      _iterator = StreamIterator(_hls(page));
    } else {
      final reply = await _get(source.uri);
      delegatedOpen = reply.uri.origin != source.uri.origin;
      if ((source.format == StreamFormat.mp4 ||
              source.format == StreamFormat.mkv) &&
          reply.response.statusCode == HttpStatus.ok &&
          reply.response.headers
                  .value(HttpHeaders.acceptRangesHeader)
                  ?.toLowerCase() ==
              'bytes' &&
          reply.response.contentLength > 0) {
        length = reply.response.contentLength;
      }
      if (_interactiveFile && length > 0) {
        _openedDirect = _mediaOrigin == null;
        final tag = reply.response.headers.value(HttpHeaders.etagHeader);
        if (tag != null && _strongValidator.hasMatch(tag)) {
          _strongTag = tag;
        }
      }
      _iterator = StreamIterator(reply.response.timeout(mediaTimeout));
    }
  }

  Future<bool> reposition(int offset) async {
    if (length <= 0) throw PlayerFailure.unsupported;
    await _iterator?.cancel();
    final reply = await _get(source.uri, offset: offset);
    _iterator = StreamIterator(reply.response.timeout(mediaTimeout));
    return reply.uri.origin != source.uri.origin;
  }

  Future<List<int>?> next() async {
    final it = _iterator!;
    final bytes = await it.moveNext() ? it.current : null;
    if (_remaining case final remaining?) {
      if (bytes == null ? remaining != 0 : bytes.length > remaining) {
        throw PlayerFailure.transport;
      }
      _remaining = remaining - (bytes?.length ?? 0);
    }
    return bytes;
  }

  // Parse the entire bounded media playlist before dispatching any segment.
  // Fail closed on master playlists, keys, alternate renditions, byte ranges
  // and every unknown tag. No playlist syntax reaches the native demuxer.
  Future<_Page> _page() async {
    final reply = await _get(
      source.uri,
      playlistRefresh: _operation == UnsupportedOperation.refresh,
    );
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in reply.response.timeout(mediaTimeout)) {
      if (bytes.length + chunk.length > _manifestLimit)
        _unsupported(UnsupportedCause.oversized);
      bytes.add(chunk);
    }
    try {
      return _parsePlaylist(reply.uri, bytes.takeBytes());
    } on FormatException {
      _unsupported(UnsupportedCause.invalidEncoding);
    }
  }

  _Page _parsePlaylist(Uri uri, List<int> bytes) {
    final lines = const LineSplitter().convert(utf8.decode(bytes));
    if (lines.isEmpty || lines.first != '#EXTM3U')
      _unsupported(UnsupportedCause.invalidHeader);
    final segments = <Uri>[];
    var sequence = 0, target = 2;
    var end = false, pending = false;
    for (final line in lines.skip(1)) {
      // RFC 8216 §4.1 comments and §4.3.2.6 wall-clock metadata
      // carry no segment instructions. Never pass either to the decoder.
      if (line.isEmpty ||
          (line.startsWith('#') && !line.startsWith('#EXT')) ||
          line.startsWith('#EXT-X-PROGRAM-DATE-TIME:')) {
        continue;
      }
      // Legacy HLS cache hints (removed in version 7) do not change
      // segment loading. This reader never caches segments for replay.
      if (line == '#EXT-X-ALLOW-CACHE:YES' || line == '#EXT-X-ALLOW-CACHE:NO') {
        continue;
      }
      if (line.startsWith('#EXTINF:')) {
        if (pending) _unsupported(UnsupportedCause.missingSegment);
        pending = true;
      } else if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        sequence =
            int.tryParse(line.split(':').last) ??
            _unsupported(UnsupportedCause.invalidSequence);
      } else if (line.startsWith('#EXT-X-TARGETDURATION:')) {
        target =
            int.tryParse(line.split(':').last) ??
            _unsupported(UnsupportedCause.invalidTargetDuration);
      } else if (line == '#EXT-X-ENDLIST') {
        end = true;
      } else if (line.startsWith('#EXT-X-VERSION:') ||
          line.startsWith('#EXT-X-PLAYLIST-TYPE:') ||
          line == '#EXT-X-INDEPENDENT-SEGMENTS') {
        continue;
      } else if (line.startsWith('#')) {
        _unsupported(UnsupportedChecks.feature(line));
      } else if (end) {
        _unsupported(UnsupportedCause.afterEnd);
      } else if (!pending) {
        _unsupported(UnsupportedCause.missingDuration);
      } else {
        // A rejected target is terminal, including URI and handoff validation
        // failures. Never let those become a format fallback or reconnect.
        try {
          _cause = InputCause.segment;
          if (_interactive && _mediaOrigin != null && _unsafeReference(line)) {
            throw PlayerFailure.refused;
          }
          final segment = uri.resolve(line);
          if (!{'http', 'https'}.contains(segment.scheme) ||
              !segment.hasAuthority ||
              segment.host.isEmpty ||
              segment.origin != uri.origin ||
              (!policy.allowsForwarding(source.uri, segment) &&
                  !_delegated(segment))) {
            throw PlayerFailure.refused;
          }
          segments.add(segment);
          _cause = null;
        } on PlayerFailure {
          rethrow;
        } catch (_) {
          throw PlayerFailure.refused;
        }
        pending = false;
      }
    }
    if (pending) _unsupported(UnsupportedCause.missingSegment);
    if (target <= 0) _unsupported(UnsupportedCause.invalidTargetDuration);
    if (target > 120) _unsupported(UnsupportedCause.targetLimit);
    if (sequence < 0) _unsupported(UnsupportedCause.invalidSequence);
    if (segments.isEmpty) _unsupported(UnsupportedCause.empty);
    return (
      sequence: sequence,
      segments: segments,
      end: end,
      refresh: Duration(milliseconds: target * 500),
    );
  }

  Stream<List<int>> _hls(_Page page) async* {
    // The entire new page was validated first. It may include the previous
    // server's history. Join the last complete segment once, then consume
    // every subsequent segment normally. A finite stream starts at the top.
    var next = page.sequence;
    if (_interactive && source.liveEdge && !page.end) {
      next += page.segments.length - 1;
    }
    while (!_closed) {
      if (next < page.sequence) throw PlayerFailure.transport;
      while (next - page.sequence < page.segments.length) {
        final reply = await _get(page.segments[next++ - page.sequence]);
        yield* reply.response.timeout(mediaTimeout);
      }
      if (page.end || _closed) return;
      final waiting = _refresh = Completer<void>();
      final timer = Timer(page.refresh, () {
        if (!waiting.isCompleted) waiting.complete();
      });
      await waiting.future;
      timer.cancel();
      _refresh = null;
      if (_closed) return;
      _operation = UnsupportedOperation.refresh;
      page = await _page();
    }
  }
}
