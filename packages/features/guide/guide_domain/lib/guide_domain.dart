import 'dart:typed_data';

/// Stable provider guide diagnostics. No payload, identifiers or free text.
enum GuideFailure implements Exception {
  commitFull('GD101'),
  commitBusy('GD102', transient: true),
  read('GD103'),
  timeout('GD104', transient: true),
  denied('GD105'),
  invalid('GD106'),
  stageFull('GD107'),
  stageBusy('GD108', transient: true),
  stage('GD109'),
  commit('GD110'),
  unavailable('GD111', transient: true),
  outage('GD112', transient: true),
  limited('GD113', transient: true),
  interrupted('GD114', transient: true),
  refused('GD115'),
  tls('GD116'),
  response('GD117'),
  download('GD118'),
  parsing('GD119'),
  timestamp('GD120'),
  limit('GD121'),
  credentials('GD122'),
  cancelled('GD123'),
  refresh('GD124'),
  readBusy('GD125'),
  readInvalid('GD126'),
  loginMissing('GD127'),
  loginDenied('GD128'),
  loginInvalid('GD129'),
  loginCleanup('GD130'),
  loginUnavailable('GD131'),
  storage('GD132'),
  stageInvalid('GD133'),
  readClosed('GD134'),
  stageClosed('GD135'),
  commitClosed('GD136'),
  serviceClosed('GD137'),
  loginClosed('GD138'),
  redirectWait('GD139', transient: true);

  const GuideFailure(this.code, {this.transient = false});
  final String code;
  final bool transient;

  bool get blocked => switch (this) {
    denied ||
    refused ||
    tls ||
    cancelled ||
    serviceClosed ||
    loginClosed ||
    loginDenied ||
    loginMissing ||
    loginInvalid ||
    loginCleanup => true,
    _ => false,
  };
}

/// A parsed server minimum. Never carry the original response header.
final class GuideRetryAfter implements Exception {
  const GuideRetryAfter(this.failure, this.until);
  final GuideFailure failure;
  final DateTime until;
}

final class Programme {
  Programme(this.title, this.start, this.stop, {this.description}) {
    if (!start.isUtc || !stop.isUtc || !stop.isAfter(start))
      throw GuideFailure.invalid;
  }
  final String title;
  final String? description;
  final DateTime start, stop;
  String get datedTime {
    String date(DateTime t) => t.toLocal().toIso8601String().split('T').first;
    final from = date(start), until = date(stop);
    return from == until
        ? '$from · $localTime'
        : '$from ${_clock(start)} – $until ${_clock(stop)}';
  }

  String get localTime => '${_clock(start)} – ${_clock(stop)}';

  String _clock(DateTime utc) {
    final value = utc.toLocal();
    return '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
  }
}

abstract interface class GuideRepository {
  DateTime? get lastSuccess;
  Future<void> refresh();
  List<Programme> read(String channel, DateTime from, DateTime until);
  void cancel();
}

/// A half-open, visible slice of an original programme or a schedule gap.
/// At an overlap prefer the most recently started show. Equal starts retain
/// the provider's stable order. Never fabricate start or end times for detail.
final class GuideSlot {
  const GuideSlot(this.from, this.until, this.show);
  final DateTime from, until;
  final Programme? show;
  bool contains(DateTime instant) =>
      !instant.isBefore(from) && instant.isBefore(until);
}

List<GuideSlot> scheduleSlots(
  DateTime from,
  DateTime until,
  List<Programme> shows,
) {
  if (!from.isUtc || !until.isUtc || !from.isBefore(until))
    throw GuideFailure.invalid;
  final boundaries = <DateTime>{from, until};
  for (final show in shows) {
    for (final t in [show.start, show.stop]) {
      if (t.isAfter(from) && t.isBefore(until)) boundaries.add(t);
    }
  }
  final points = boundaries.toList()..sort();
  final result = <GuideSlot>[];
  for (var i = 1; i < points.length; i++) {
    final start = points[i - 1];
    Programme? active;
    for (final show in shows) {
      if (!show.start.isAfter(start) &&
          show.stop.isAfter(start) &&
          (active == null || show.start.isAfter(active.start)))
        active = show;
    }
    final same = result.isNotEmpty && identical(result.last.show, active);
    result.add(
      GuideSlot(same ? result.removeLast().from : start, points[i], active),
    );
  }
  return List.unmodifiable(result);
}

typedef GuideChannel = ({
  String id,
  String label,
  String? quality,
  List<GuideSlot> slots,
});

abstract interface class ScheduleSource {
  /// A failed programme read can coexist with visible, tunable channels.
  GuideFailure? get readFailure;
  bool hasEarlier(String id, DateTime before);
  Stream<void> get changes;
  List<GuideChannel> readWindow(
    String? group,
    int offset,
    int limit,
    DateTime from,
    DateTime until,
  );
  Future<Uint8List?> logo(String id);
  void cancelLogos();
}

/// Only the operation accepting a new address takes sensitive input.
/// Consumers receive timestamps and typed failures, never a stored URL.
abstract interface class ExtraGuideRepository {
  DateTime? get saved;
  Future<void> replace(String address);
  Future<void> refresh();
  Future<void> remove();
  void cancel();
}

abstract final class MatchPage {
  static const resultsPerPage = 5;
  static const start = 0;
  static int next(int page) => page + 1;
  static int previous(int page) => page - 1;
}

enum ScheduleFeed { provider, extra }

typedef Station = ({ScheduleFeed feed, String id});
typedef MatchPreview = ({Station station, String? name, Programme? programme});

/// Both the window query and returned timestamps use this same correction.
/// Stored timestamps are UTC and are never rewritten when a setting changes.
final class ScheduleCorrection {
  const ScheduleCorrection({
    required this.manual,
    required this.automatic,
    required this.missing,
    required this.provider,
    required this.extra,
    required this.channel,
  });
  final Station? manual, automatic;
  final bool missing;
  final int provider, extra, channel;
  Station? get selected => manual ?? automatic;
  Duration adjustment(ScheduleFeed feed) => Duration(
    minutes: channel + (feed == ScheduleFeed.provider ? provider : extra),
  );
  Programme project(
    ScheduleFeed feed,
    String title,
    DateTime start,
    DateTime end, {
    String? description,
  }) {
    final shift = adjustment(feed);
    return Programme(
      title,
      start.add(shift),
      end.add(shift),
      description: description,
    );
  }
}

abstract interface class CorrectionRepository {
  ScheduleCorrection settings(String live);
  List<MatchPreview> search(String live, String query, int offset, DateTime at);
  void save(String live, Station? manual, int provider, int extra, int channel);
}
