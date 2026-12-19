import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:network_core/network_core.dart';

import 'artwork.dart';

class DioTransport implements NetworkTransport {
  DioTransport(
    NetworkLimits limits, {
    this.resolve = InternetAddress.lookup,
    this.connect = Socket.startConnect,
  }) : _dio = Dio(
         BaseOptions(
           connectTimeout: limits.connect,
           sendTimeout: limits.read,
           receiveTimeout: limits.read,
           followRedirects: false,
           responseType: ResponseType.stream,
           validateStatus: (_) => true,
         ),
       );
  final Dio _dio;
  final Future<List<InternetAddress>> Function(String) resolve;
  final Future<ConnectionTask<Socket>> Function(InternetAddress, int) connect;
  bool _closed = false;
  // A pool-wide active flag cannot distinguish a relock from a different
  // poster still in flight. Own each anonymous connection through completion.
  Dio _imageClient(CancelToken token, NetworkRequest request) {
    final poster = request.poster;
    bool active() =>
        !_closed && !token.isCancelled && (poster == null || poster.active());
    return Dio(_dio.options.copyWith(headers: const {}))
      ..httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () => HttpClient()
          ..findProxy = ((_) => 'DIRECT')
          ..connectionFactory = (uri, proxy, _) {
            if (proxy != null || !active()) throw NetworkFailure.refused;
            return connectArtwork(
              uri,
              active,
              checkedPoster: poster == null ? null : request.uri,
              resolve: resolve,
              connect: connect,
            );
          },
      );
  }

  @override
  Future<NetworkResponse> dispatch(
    NetworkRequest request,
    Future<void> abort,
  ) async {
    final token = CancelToken();
    final image = request.publicArtwork ? _imageClient(token, request) : null;
    unawaited(
      abort.then((_) {
        token.cancel();
        image?.close(force: true);
      }),
    );
    try {
      final pool = image ?? _dio;
      final reply = await pool.requestUri<ResponseBody>(
        request.uri,
        options: Options(
          method: request.method.name.toUpperCase(),
          headers: Map.of(request.headers),
        ),
        data: request.body == null ? null : Uint8List.fromList(request.body!),
        cancelToken: token,
      );
      final status = reply.statusCode;
      final body = reply.data;
      if (status == null || body == null) throw NetworkFailure.invalidResponse;
      final stream = body.stream.transform(
        StreamTransformer<Uint8List, List<int>>.fromHandlers(
          handleError: (error, stack, sink) =>
              sink.addError(_failure(error, streaming: true)),
        ),
      );
      Stream<List<int>> releaseOnDone() async* {
        try {
          yield* stream;
        } finally {
          image?.close(force: true);
        }
      }

      return NetworkResponse(
        status,
        NetworkHeaders(reply.headers.map),
        image == null ? stream : releaseOnDone(),
      );
    } catch (error) {
      image?.close(force: true);
      final cause = error is DioException ? error.error : error;
      if (cause is NetworkRefusal) throw cause;
      throw _failure(error);
    }
  }

  NetworkFailure _failure(Object error, {bool streaming = false}) {
    final cause = error is DioException ? error.error : error;
    if (cause is NetworkFailure) return cause;
    if (cause is TlsException) return NetworkFailure.tls;
    if (error is DioException) {
      switch (error.type) {
        case DioExceptionType.badCertificate:
          return NetworkFailure.tls;
        case DioExceptionType.cancel:
          return NetworkFailure.cancelled;
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.transformTimeout:
          return NetworkFailure.timeout;
        default:
          break;
      }
    }
    if (streaming) return NetworkFailure.interrupted;
    if (cause is SocketException ||
        error is DioException &&
            error.type == DioExceptionType.connectionError) {
      return NetworkFailure.offline;
    }
    return NetworkFailure.invalidResponse;
  }

  @override
  void close() {
    _closed = true;
    _dio.close(force: true);
  }
}
