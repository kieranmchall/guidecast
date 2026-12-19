part of 'database_core.dart';

/// An in-progress item that still exists and is playable. The episode
/// identity and title come from this series' current local cache.
typedef UnfinishedRow = ({
  LibraryKey listing,
  String title,
  String? rating,
  String? format,
  String? episodeId,
  String? episodeTitle,
  Duration position,
});

final _epoch = RegExp(r'^[0-9]{1,10}$|^[0-9]{13}$');

/// Normalised UTC milliseconds for the local date index. Invalid and empty
/// dates, including the provider's zero sentinel, use the first publication.
/// Do not let a timezone-less timestamp depend on the device time zone.
int? additionMillis(String? raw) {
  final value = raw?.trim();
  if (value == null || value.isEmpty) return null;
  if (_epoch.hasMatch(value)) {
    final epoch = int.parse(value);
    if (epoch == 0) return null;
    return value.length == 13 ? epoch : epoch * 1000;
  }
  final match = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2})(?:[T ]([01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(Z|[+-](?:[01]\d|2[0-3]):?[0-5]\d)?)?$',
  ).firstMatch(value);
  if (match == null) return null;
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  final date = DateTime.utc(year, month, day);
  if (date.year != year || date.month != month || date.day != day) return null;
  if (match[4] == null) return date.millisecondsSinceEpoch;
  return DateTime.tryParse(match[5] == null ? '${value}Z' : value)
      ?.millisecondsSinceEpoch;
}
