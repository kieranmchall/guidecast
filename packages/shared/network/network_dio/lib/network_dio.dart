import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:network_core/network_core.dart';

import 'src/artwork.dart';

/// Separate provider and anonymous image pools per session. Use platform certificate and hostname
/// verification unchanged. Never attach a logging interceptor.
NetworkClient createNetworkClient(
  OriginPolicy policy, {
  NetworkLimits? limits,
}) {
  final config = limits ?? NetworkLimits();
  return ScopedNetworkClient(_DioTransport(config), policy, config);
}

class _DioTransport implements NetworkTransport {
  _DioTransport(NetworkLimits limits)
    : _dio = Dio(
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
  bool _closed = false;
  late final _images = Dio(_dio.options.copyWith(headers: const {}))
    ..httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => HttpClient()
        ..findProxy = ((_) => 'DIRECT')
        ..connectionFactory = (uri, proxy, _) {
          if (proxy != null || _closed) throw NetworkFailure.refused;
          return connectArtwork(uri, () => !_closed);
        },
    );

  @override
  Future<NetworkResponse> dispatch(
    NetworkRequest request,
    Future<void> abort,
  ) async {
    final token = CancelToken();
    unawaited(abort.then((_) => token.cancel()));
    try {
      final pool = request.publicArtwork ? _images : _dio;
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
      return NetworkResponse(status, NetworkHeaders(reply.headers.map), stream);
    } catch (error) {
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
    _images.close(force: true);
    _dio.close(force: true);
  }
}
