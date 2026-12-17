part of 'engine.dart';

const _timeout = Duration(seconds: 15);
const _manifestLimit = 1024 * 1024;

typedef _Page = ({
  int sequence,
  List<Uri> segments,
  bool end,
  Duration refresh,
});

/// A per-tune, non-Dio media transport. No cookies, automatic redirects,
/// certificate overrides or forwarded provider headers.
final class _MediaInput {
  _MediaInput(
    this.policy,
    this._source, {
    required bool useEnvironmentProxy,
    required this.approve,
    required this.approved,
  }) {
    _client = HttpClient()
      ..autoUncompress = false
      ..connectionTimeout = _timeout;
    // Only the trusted Cloud smoke opts into Dart's managed environment
    // routing. The app keeps its direct-only media policy.
    if (!useEnvironmentProxy) _client.findProxy = (_) => 'DIRECT';
  }

  final OriginPolicy policy;
  final Future<bool> Function(String)? approve;
  final Set<(String, String)> approved;
  String? _mediaOrigin;

  bool _permitted(Uri uri) =>
      policy.allowsForwarding(source.uri, uri) ||
      (_mediaOrigin != null &&
          uri.hasAuthority &&
          uri.origin == _mediaOrigin &&
          policy.isMediaCandidate(source.uri, uri) &&
          source.permitsHandoff?.call(uri) == true);

  Future<Uri> _redirect(Uri from, String location, {required bool root}) async {
    if (location.trim().isEmpty ||
        location.contains(r'\') ||
        location.contains(RegExp(r'[\x00-\x20\x7f]')))
      throw PlayerFailure.refused;
    final target = from.resolve(location);
    if (policy.allowsForwarding(source.uri, from) &&
        policy.allowsForwarding(from, target))
      return target;

    // A delegated host cannot refer us back to the login origin or to a
    // third server. Follow only its own clean same-origin paths.
    if (from.origin == _mediaOrigin) {
      if (target.hasAuthority &&
          target.origin == _mediaOrigin &&
          _permitted(target))
        return target;
      throw PlayerFailure.refused;
    }
    final ask = approve;
    if (ask == null ||
        !root ||
        from.origin != source.uri.origin ||
        !policy.isMediaCandidate(source.uri, target) ||
        source.permitsHandoff?.call(target) != true ||
        (_mediaOrigin != null && target.origin != _mediaOrigin)) {
      throw PlayerFailure.refused;
    }
    final grant = (source.uri.origin, target.origin);
    if (!approved.contains(grant)) {
      if (!await ask(target.origin) || _closed) throw PlayerFailure.refused;
      approved.add(grant);
    }
    _mediaOrigin = target.origin;
    return target;
  }

  MediaSource? _source;
  MediaSource get source => _source ?? (throw PlayerFailure.cancelled);
  Completer<void>? _refresh;
  late final HttpClient _client;
  bool _closed = false;
  MediaStage stage = MediaStage.connection;
  int length = -1;
  StreamIterator<List<int>>? _iterator;

  void close() {
    _closed = true;
    _source = null;
    _refresh?.complete();
    _client.close(force: true);
    unawaited(_iterator?.cancel().catchError((Object _) {}));
    _iterator = null;
  }

  Future<({Uri uri, HttpClientResponse response})> _get(
    Uri start, [
    int offset = 0,
  ]) async {
    var uri = start;
    for (var hop = 0; hop <= 5; hop++) {
      if (_closed) throw PlayerFailure.cancelled;
      if (!_permitted(uri)) throw PlayerFailure.refused;
      stage = MediaStage.connection;
      final request = await _client.getUrl(uri).timeout(_timeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (offset > 0)
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
      stage = MediaStage.headers;
      final response = await request.close().timeout(_timeout);
      stage = MediaStage.response;
      final status = response.statusCode;
      if (status == 401 || status == 403) throw PlayerFailure.authentication;
      // Explicit backoff takes precedence over a redirect or format fallback.
      if (status == 509 ||
          (status >= 300 &&
              response.headers[HttpHeaders.retryAfterHeader] != null)) {
        throw PlayerFailure.refused;
      }
      if ([301, 302, 303, 307, 308].contains(status)) {
        final locations = response.headers[HttpHeaders.locationHeader];
        await response.listen(null).cancel();
        if (locations == null || locations.length != 1 || hop == 5)
          throw PlayerFailure.refused;
        try {
          uri = await _redirect(
            uri,
            locations.single,
            root: start == source.uri,
          );
        } catch (_) {
          throw PlayerFailure.refused;
        }
        continue;
      }
      if (start == source.uri &&
          (source.format == StreamFormat.hls ||
              source.format == StreamFormat.transportStream) &&
          (status == 404 || status == 415)) {
        throw PlayerFailure.unsupported;
      }
      // A segment can age out of a live playlist before the reader gets it.
      // Reopen the playlist under the session's bounded retry budget.
      if (source.format == StreamFormat.hls &&
          start != source.uri &&
          status == 404) {
        throw PlayerFailure.transport;
      }
      if (status >= 400 && status < 500 && status != 408) {
        throw PlayerFailure.refused;
      }
      if (response.statusCode != (offset > 0 ? 206 : 200))
        throw PlayerFailure.transport;
      if (offset > 0 &&
          response.headers.value(HttpHeaders.contentRangeHeader) !=
              'bytes $offset-${length - 1}/$length')
        throw PlayerFailure.transport;
      stage = MediaStage.stream;
      return (uri: uri, response: response);
    }
    throw PlayerFailure.refused;
  }

  Future<void> start() async {
    if (source.format == StreamFormat.hls) {
      final page = await _page();
      _iterator = StreamIterator(_hls(page));
    } else {
      final reply = await _get(source.uri);
      if (source.format == StreamFormat.mp4 &&
          reply.response.headers.value(HttpHeaders.acceptRangesHeader) ==
              'bytes' &&
          reply.response.contentLength > 0) {
        length = reply.response.contentLength;
      }
      _iterator = StreamIterator(reply.response.timeout(_timeout));
    }
  }

  Future<void> reposition(int offset) async {
    if (length <= 0) throw PlayerFailure.unsupported;
    await _iterator?.cancel();
    final reply = await _get(source.uri, offset);
    _iterator = StreamIterator(reply.response.timeout(_timeout));
  }

  Future<List<int>?> next() async {
    final it = _iterator!;
    return await it.moveNext() ? it.current : null;
  }

  // Parse the entire bounded media playlist before dispatching any segment.
  // Fail closed on master playlists, keys, alternate renditions, byte ranges
  // and every unknown tag. No playlist syntax reaches the native demuxer.
  Future<_Page> _page() async {
    final reply = await _get(source.uri);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in reply.response.timeout(_timeout)) {
      if (bytes.length + chunk.length > _manifestLimit)
        throw PlayerFailure.unsupported;
      bytes.add(chunk);
    }
    try {
      return _parsePlaylist(reply.uri, bytes.takeBytes());
    } on FormatException {
      throw PlayerFailure.unsupported;
    }
  }

  _Page _parsePlaylist(Uri uri, List<int> bytes) {
    final lines = const LineSplitter().convert(utf8.decode(bytes));
    if (lines.isEmpty || lines.first != '#EXTM3U')
      throw PlayerFailure.unsupported;
    final segments = <Uri>[];
    var sequence = 0, target = 2;
    var end = false, pending = false;
    for (final line in lines.skip(1)) {
      if (line.isEmpty) continue;
      if (line.startsWith('#EXTINF:')) {
        if (pending) throw PlayerFailure.unsupported;
        pending = true;
      } else if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        sequence = int.parse(line.split(':').last);
      } else if (line.startsWith('#EXT-X-TARGETDURATION:')) {
        target = int.parse(line.split(':').last);
      } else if (line == '#EXT-X-ENDLIST') {
        end = true;
      } else if (line.startsWith('#EXT-X-VERSION:') ||
          line.startsWith('#EXT-X-PLAYLIST-TYPE:') ||
          line == '#EXT-X-INDEPENDENT-SEGMENTS') {
        continue;
      } else if (line.startsWith('#') || !pending || end) {
        throw PlayerFailure.unsupported;
      } else {
        final segment = uri.resolve(line);
        if (!segment.hasAuthority ||
            segment.origin != uri.origin ||
            !_permitted(segment))
          throw PlayerFailure.refused;
        segments.add(segment);
        pending = false;
      }
    }
    if (segments.isEmpty ||
        pending ||
        target <= 0 ||
        target > 120 ||
        sequence < 0) {
      throw PlayerFailure.unsupported;
    }
    return (
      sequence: sequence,
      segments: segments,
      end: end,
      refresh: Duration(milliseconds: target * 500),
    );
  }

  Stream<List<int>> _hls(_Page page) async* {
    var next = page.sequence;
    while (!_closed) {
      if (next < page.sequence) throw PlayerFailure.transport;
      while (next - page.sequence < page.segments.length) {
        final reply = await _get(page.segments[next++ - page.sequence]);
        yield* reply.response.timeout(_timeout);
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
      page = await _page();
    }
  }
}
