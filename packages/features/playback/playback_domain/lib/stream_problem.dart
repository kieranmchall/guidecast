/// Stable media request codes, independent of player vendor and enum order.
enum StreamOperation {
  open('1'),
  refresh('2'),
  segment('3'),
  range('4'),
  read('5'),
  resume('6');

  const StreamOperation(this.code);
  final String code;
}

enum StreamStage {
  connection('1'),
  headers('2'),
  response('3'),
  manifest('4'),
  stream('5');

  const StreamStage(this.code);
  final String code;
}

enum StreamCause {
  policy('01'),
  tls('02'),
  missingRedirect('03'),
  emptyRedirect('04'),
  invalidRedirect('05'),
  crossOrigin('06'),
  sameOriginPolicy('07'),
  redirectLimit('08'),
  backoff('09'),
  rateLimit('10'),
  denied('11'),
  unavailable('12'),
  server('13'),
  login('14'),
  hostChange('15'),
  portChange('16'),
  schemeChange('17'),
  onward('18'),
  unsafe('19'),
  address('20'),
  segment('21'),
  range('22'),
  representation('23'),
  interrupted('24'),
  missingValidator('25'),
  unsatisfiedRange('26'),
  unknown('00');

  const StreamCause(this.code);
  final String code;
}

final class StreamProblem {
  const StreamProblem(this.operation, this.stage, this.cause);
  final StreamOperation operation;
  final StreamStage stage;
  final StreamCause cause;
  String get code => 'N${operation.code}${stage.code}${cause.code}';
}

abstract interface class StreamFailureSource {
  StreamProblem? get streamProblem;
}
