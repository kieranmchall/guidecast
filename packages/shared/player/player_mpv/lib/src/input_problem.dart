part of 'transport.dart';

extension MediaInputFailure on MediaInput {
  PlayerFailure failure(Object error) => error == PlayerFailure.refused
      ? refusalFailure
      : error is PlayerFailure
      ? error
      : error is TlsException
      ? PlayerFailure.refused
      : PlayerFailure.transport;

  InputProblem? problem(Object error) {
    if (!_interactive ||
        error == PlayerFailure.cancelled ||
        error == PlayerFailure.unsupported)
      return null;
    final cause = error is TlsException
        ? InputCause.tls
        : error == PlayerFailure.authentication
        ? InputCause.login
        : _cause ??
              switch (error) {
                PlayerFailure.refused => _blocked(),
                PlayerFailure.serverRejected => InputCause.server,
                PlayerFailure.transport ||
                SocketException() ||
                TimeoutException() => InputCause.interrupted,
                _ => InputCause.unknown,
              };
    return (
      operation:
          stage == MediaStage.stream &&
              _request == InputOperation.open &&
              source.format != StreamFormat.hls
          ? InputOperation.read
          : _request,
      stage: cause == InputCause.segment
          ? InputStage.manifest
          : switch (stage) {
              MediaStage.connection => InputStage.connection,
              MediaStage.headers => InputStage.headers,
              MediaStage.response => InputStage.response,
              MediaStage.stream => InputStage.stream,
            },
      cause: cause,
    );
  }

  InputCause _blocked() => switch (redirectDetail) {
    RedirectDetail.providerHostChange => InputCause.hostChange,
    RedirectDetail.providerPortChange => InputCause.portChange,
    RedirectDetail.providerSchemeChange => InputCause.schemeChange,
    RedirectDetail.onwardRedirect => InputCause.onward,
    RedirectDetail.unsafeReference => InputCause.unsafe,
    null => switch (refusal) {
      MediaRefusal.localPolicy
          when stage == MediaStage.connection && delegatedResponse =>
        InputCause.address,
      MediaRefusal.localPolicy => InputCause.policy,
      MediaRefusal.tls => InputCause.tls,
      MediaRefusal.missingRedirect => InputCause.missingRedirect,
      MediaRefusal.emptyRedirect => InputCause.emptyRedirect,
      MediaRefusal.invalidRedirect => InputCause.invalidRedirect,
      MediaRefusal.crossOrigin => InputCause.crossOrigin,
      MediaRefusal.sameOriginPolicy => InputCause.sameOriginPolicy,
      MediaRefusal.redirectLimit => InputCause.redirectLimit,
      MediaRefusal.backoff => InputCause.backoff,
      MediaRefusal.rateLimit => InputCause.rateLimit,
      MediaRefusal.restricted => InputCause.denied,
    },
  };
}
