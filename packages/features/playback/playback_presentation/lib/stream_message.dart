part of 'playback_presentation.dart';

String _streamMessage(StreamProblem problem) {
  final reason = switch (problem.cause) {
    StreamCause.policy =>
      'Guidecast couldn’t approve this stream. Check the provider settings.',
    StreamCause.tls =>
      'Guidecast couldn’t verify the secure connection. Contact your provider.',
    StreamCause.missingRedirect =>
      'The server left out the new stream address. Try again later.',
    StreamCause.emptyRedirect =>
      'The server sent an empty stream address. Try again later.',
    StreamCause.invalidRedirect =>
      'The server sent an invalid stream address. Try again later.',
    StreamCause.crossOrigin =>
      'Guidecast couldn’t verify the new media server. Try again later.',
    StreamCause.sameOriginPolicy =>
      'Guidecast couldn’t follow the server’s new path. Try again later.',
    StreamCause.redirectLimit =>
      'The server redirected too many times. Try again later.',
    StreamCause.backoff =>
      'The server asked Guidecast to wait. Try again later.',
    StreamCause.rateLimit =>
      'The server is limiting requests. Try again later.',
    StreamCause.denied =>
      'The media server denied access. Check availability with your provider.',
    StreamCause.unavailable =>
      'This stream is unavailable. Check the library later.',
    StreamCause.server =>
      'The server couldn’t serve this stream. Try again later.',
    StreamCause.login => 'The provider rejected access. Check your account.',
    StreamCause.hostChange =>
      'Guidecast couldn’t verify a change of media server. Try again later.',
    StreamCause.portChange =>
      'Guidecast couldn’t verify a change of server port. Try again later.',
    StreamCause.schemeChange =>
      'The server changed the connection type. Contact your provider.',
    StreamCause.onward =>
      'A media server redirected to another server. Try again later.',
    StreamCause.unsafe =>
      'The new stream address contains restricted data. Try again later.',
    StreamCause.address =>
      'Guidecast couldn’t verify a public media address. Try again later.',
    StreamCause.segment =>
      'The playlist points to a blocked video segment. Try again later.',
    StreamCause.range =>
      'The server returned an invalid part of the video. Try again later.',
    StreamCause.representation =>
      'The server returned a different video file. Try again later.',
    StreamCause.missingValidator =>
      'The server left out the file identifier. Try again later.',
    StreamCause.unsatisfiedRange =>
      problem.operation == StreamOperation.resume
          ? 'The server can’t resume at the saved position. Start over or exit to keep your place.'
          : 'The server can’t play from this position. Try again later.',
    StreamCause.interrupted =>
      'The media connection was interrupted. Try again later.',
    StreamCause.unknown => 'The stream request failed. Try again later.',
  };
  return '$reason (${problem.code})';
}
