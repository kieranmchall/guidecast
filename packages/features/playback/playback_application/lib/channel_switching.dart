part of 'playback_application.dart';

/// Local projections only. The host supplies the active group's visible
/// ordering, including favourites, without moving the guide focus or time.
/// Indexes exclude restricted rows. Return null at either boundary.
abstract interface class ChannelDirectory {
  int? indexOf(String id);
  LiveChannel? at(int index);

  /// Recheck current membership and access. History may span groups.
  LiveChannel? accessible(String id);
  ChannelProgrammes programmes(String id);
}

typedef ChannelProgrammes = ({
  String? current,
  String? next,
  DateTime? start,
  DateTime? end,
});

typedef ChannelBanner = ({
  String channel,
  String? current,
  String? next,
  double? progress,
});

extension ChannelProgress on ChannelBanner {
  int? get percentage => progress == null ? null : (progress! * 100).floor();
}

/// One per full-screen visit. Only identifiers survive an input burst.
/// All requests still go through the session's normal single-stream path.
final class ChannelSwitching {
  ChannelSwitching(
    this._session,
    this._directory, {
    DateTime Function() now = DateTime.now,
    this.onSwitch,
  }) : _now = now;

  final void Function()? onSwitch;
  final PlaybackSession _session;
  final ChannelDirectory _directory;
  final DateTime Function() _now;
  static const settle = Duration(milliseconds: 120);
  Timer? _pending;
  String? _requested;
  Object? _selection;
  bool _closed = false;

  bool get _enabled =>
      !_closed &&
      _session.channelId != null &&
      switch (_session.status) {
        LiveStatus.playing ||
        LiveStatus.loading ||
        LiveStatus.reconnecting ||
        LiveStatus.failed => true,
        _ => false,
      };

  LiveChannel? _resolve(String id) {
    final row = _directory.accessible(id);
    return row?.id == id ? row : null;
  }

  LiveChannel? _inGroup(String id) {
    final index = _directory.indexOf(id);
    if (index == null || _directory.at(index)?.id != id) return null;
    return _resolve(id);
  }

  LiveChannel? _neighbour(bool forward) {
    if (!_enabled) return null;
    final anchor = _selection == _session._selection ? _requested : null;
    final id = anchor ?? _session.channelId!;
    final index = _directory.indexOf(id);
    // The viewer may have changed groups while the preview kept playing.
    if (index == null && !forward) return null;
    final next = (index ?? -1) + (forward ? 1 : -1);
    if (next < 0) return null;
    final row = _directory.at(next);
    return row == null || row.id == id ? null : _resolve(row.id);
  }

  bool canStep({required bool forward}) => _neighbour(forward) != null;

  void step({required bool forward}) {
    final target = _neighbour(forward);
    if (target == null) return;
    cancel();
    if (target.id == _session.channelId) return;
    _requested = target.id;
    _selection = _session._selection;
    _pending = Timer(settle, () {
      final id = _requested;
      final current = _selection == _session._selection;
      cancel();
      if (!current || !_enabled || id == null) return;
      final channel = _inGroup(id);
      if (channel != null) _switch(channel);
    });
  }

  LiveChannel? get _previous {
    final id = _session._previous;
    if (!_enabled || id == null || id == _session.channelId) return null;
    return _resolve(id);
  }

  bool get canReturn => _previous != null;

  void previous() {
    cancel();
    final channel = _previous;
    if (channel != null) _switch(channel);
  }

  void _switch(LiveChannel channel) {
    _session.tune(channel);
    onSwitch?.call();
  }

  ChannelBanner? get banner {
    if (!_enabled || _session.status != LiveStatus.playing) return null;
    final row = _resolve(_session.channelId!);
    if (row == null) return null;
    final guide = _directory.programmes(row.id);
    final start = guide.start, end = guide.end;
    final now = _now();
    final current =
        start != null &&
        end != null &&
        !now.isBefore(start) &&
        now.isBefore(end) &&
        guide.current != null;
    return (
      channel: row.label ?? row.id,
      current: current ? guide.current : null,
      next: guide.next,
      progress: current
          ? now.difference(start).inMicroseconds /
                end.difference(start).inMicroseconds
          : null,
    );
  }

  void cancel() {
    _pending?.cancel();
    _pending = null;
    _selection = null;
    _requested = null;
  }

  void dispose() {
    _closed = true;
    cancel();
  }
}
