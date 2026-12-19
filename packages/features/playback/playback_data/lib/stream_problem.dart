part of 'playback_data.dart';

StreamProblem? _problem(InputProblem? issue, {bool resuming = false}) {
  if (issue == null) return null;
  return StreamProblem(
    switch (issue.operation) {
      InputOperation.open => StreamOperation.open,
      InputOperation.refresh => StreamOperation.refresh,
      InputOperation.segment => StreamOperation.segment,
      InputOperation.range =>
        resuming ? StreamOperation.resume : StreamOperation.range,
      InputOperation.read => StreamOperation.read,
    },
    switch (issue.stage) {
      InputStage.connection => StreamStage.connection,
      InputStage.headers => StreamStage.headers,
      InputStage.response => StreamStage.response,
      InputStage.manifest => StreamStage.manifest,
      InputStage.stream => StreamStage.stream,
    },
    switch (issue.cause) {
      InputCause.policy => StreamCause.policy,
      InputCause.tls => StreamCause.tls,
      InputCause.missingRedirect => StreamCause.missingRedirect,
      InputCause.emptyRedirect => StreamCause.emptyRedirect,
      InputCause.invalidRedirect => StreamCause.invalidRedirect,
      InputCause.crossOrigin => StreamCause.crossOrigin,
      InputCause.sameOriginPolicy => StreamCause.sameOriginPolicy,
      InputCause.redirectLimit => StreamCause.redirectLimit,
      InputCause.backoff => StreamCause.backoff,
      InputCause.rateLimit => StreamCause.rateLimit,
      InputCause.denied => StreamCause.denied,
      InputCause.unavailable => StreamCause.unavailable,
      InputCause.server => StreamCause.server,
      InputCause.login => StreamCause.login,
      InputCause.hostChange => StreamCause.hostChange,
      InputCause.portChange => StreamCause.portChange,
      InputCause.schemeChange => StreamCause.schemeChange,
      InputCause.onward => StreamCause.onward,
      InputCause.unsafe => StreamCause.unsafe,
      InputCause.address => StreamCause.address,
      InputCause.segment => StreamCause.segment,
      InputCause.range => StreamCause.range,
      InputCause.representation => StreamCause.representation,
      InputCause.interrupted => StreamCause.interrupted,
      InputCause.missingValidator => StreamCause.missingValidator,
      InputCause.unsatisfiedRange => StreamCause.unsatisfiedRange,
      InputCause.unknown => StreamCause.unknown,
    },
  );
}
