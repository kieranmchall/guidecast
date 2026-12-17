enum GuideFailure implements Exception {
  unavailable,
  denied,
  invalid,
  storage,
  cancelled,
}

final class Programme {
  Programme(this.title, this.start, this.stop) {
    if (!start.isUtc || !stop.isUtc || !stop.isAfter(start))
      throw GuideFailure.invalid;
  }
  final String title;
  final DateTime start, stop;
  String get localTime {
    String clock(DateTime utc) {
      final value = utc.toLocal();
      return '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
    }

    return '${clock(start)} – ${clock(stop)}';
  }
}

abstract interface class GuideRepository {
  DateTime? get lastSuccess;
  Future<void> refresh();
  List<Programme> read(String channel, DateTime from, DateTime until);
  void cancel();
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
