import 'package:database_core/database_core.dart';
import 'package:guide_application/guide_application.dart';
import 'package:guide_domain/guide_domain.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';

/// A read-only view over the guide's group and schedule. Full-screen
/// stepping must not move focus, fetch artwork or change the guide window.
final class GuideChannels implements ChannelDirectory {
  GuideChannels(this._database, this._guide, this._group, this._allowed);
  final LocalDatabase _database;
  final RefreshGuide _guide;
  final String? Function() _group;
  final bool Function(String) _allowed;

  LiveChannel? _find(String id, LiveLookup lookup) {
    try {
      final row = _database.liveChannel(id, lookup, group: _group());
      if (row == null || !_allowed(row.id)) return null;
      return LiveChannel(row.id, label: row.title);
    } on DatabaseFailure {
      // A missing local projection cannot authorise a tune or reveal a label.
      return null;
    }
  }

  @override
  LiveChannel? adjacent(String id, {required bool forward}) =>
      _find(id, forward ? LiveLookup.next : LiveLookup.previous);

  @override
  LiveChannel? inGroup(String id) => _find(id, LiveLookup.inGroup);

  @override
  LiveChannel? accessible(String id) => _find(id, LiveLookup.accessible);

  @override
  ChannelProgrammes programmes(String id) {
    const missing = (current: null, next: null, start: null, end: null);
    if (!_allowed(id)) return missing;
    try {
      final guide = _guide.nowNext(id);
      return (
        current: guide.now?.title,
        next: guide.next?.title,
        start: guide.now?.start,
        end: guide.now?.stop,
      );
    } on GuideFailure {
      return missing;
    }
  }
}
