import 'dart:async';

import 'package:database_core/database_core.dart';
import 'package:test/test.dart';

part 'home.dart';
part 'subtitle_offsets.dart';
part 'channel_switching.dart';
part 'search.dart';

final class MemoryDatabase implements LocalDatabase {
  final _events = StreamController<DatabaseChange>.broadcast();
  final _firstSeen = <LibraryKey, int>{};
  @override
  List<ListingRow> recentTitles(
    LibraryKind kind,
    int limit, {
    int offset = 0,
  }) => _recent(this, kind, limit, offset);
  @override
  List<UnfinishedRow> unfinishedTitles(
    int limit, {
    int offset = 0,
    bool Function(UnfinishedRow)? supported,
  }) => _unfinished(this, limit, offset, supported);

  final _choices = <SubtitleKey, SubtitleChoice>{};
  final _bindings = <SubtitleKey, SubtitleBinding>{};
  @override
  late final subtitleChoices = SubtitleChoices(
    revokeArchive: () {
      _check();
      _bindings.clear();
    },
    archiveSample: () => resetPending ? null : _bindings.values.firstOrNull,
    read: (key) {
      if (!_progressAllowed(key.item)) return null;
      final choice = _choices[key] ?? const SubtitleChoice.none();
      if (choice.digest case final digest?) {
        return SubtitleChoice.file(digest, binding: _bindings[key]);
      }
      return choice;
    },
    save: (key, value) {
      if (!_progressAllowed(key.item)) return false;
      _bindings.remove(key);
      if (value.binding case final link?) {
        if (_bindings.length == SubtitleChoices.archiveLimit) {
          _bindings.remove(_bindings.keys.first);
        }
        _bindings[key] = link;
      }
      if (value.selected) {
        _choices[key] = value.digest == null
            ? value
            : SubtitleChoice.file(value.digest!);
      } else {
        _choices.remove(key);
      }
      return true;
    },
  );

  final _offsets = <SubtitleKey, Duration>{};
  @override
  late final subtitleOffsets = SubtitleOffsets(
    read: (key) =>
        _progressAllowed(key.item) ? _offsets[key] ?? Duration.zero : null,
    save: (key, value) {
      if (!_progressAllowed(key.item)) return false;
      if (value == Duration.zero) {
        _offsets.remove(key);
      } else {
        _offsets[key] = value;
      }
      return true;
    },
  );

  final _progress = <ProgressKey, WatchProgress>{};
  bool _progressAllowed(ProgressKey key) {
    if (!containsListing(key.listing)) return false;
    if (key.episodeId == null) return true;
    final row = _rows[LibraryKind.series]!.singleWhere(
      (r) => r.id == key.listing.id,
    );
    return _episodes[(row.id, row.title)]?.rows.any(
          (episode) => episode.id == key.episodeId,
        ) ??
        false;
  }

  @override
  late final progress = ProgressStore(
    read: (key) => _progressAllowed(key) ? _progress[key] : null,
    allowed: _progressAllowed,
    persist: (key, value) {
      if (!_progressAllowed(key)) return false;
      if (value == null) {
        if (_progress.remove(key) == null) return true;
      } else {
        _progress[key] = value;
      }
      _events.add(DatabaseChange.progress);
      return true;
    },
  );

  final _protected = <LibraryKey>{};
  final _unlocked = <LibraryKey>{};
  PinAttempts _attempts = (failures: 0, retryAfter: null);
  bool _resetPending = false;
  @override
  bool get resetPending {
    _check();
    return _resetPending;
  }

  @override
  void markResetPending() {
    _check();
    _resetPending = true;
    _events.add(DatabaseChange.reset);
    progress.invalidate();
  }

  @override
  PinAttempts get pinAttempts {
    _check();
    return _attempts;
  }

  @override
  void recordAttempts(PinAttempts attempts) {
    _check();
    _attempts = attempts;
  }

  @override
  bool get hasProtection {
    _check();
    return _protected.isNotEmpty;
  }

  @override
  GroupAccess groupAccess(LibraryKey key) {
    _check();
    if (!_protected.contains(key)) return GroupAccess.normal;
    return _unlocked.contains(key) ? GroupAccess.unlocked : GroupAccess.locked;
  }

  @override
  void setProtected(LibraryKey key, {required bool enabled}) {
    _check();
    _unlocked.remove(key);
    if (enabled) {
      _protected.add(key);
    } else {
      _protected.remove(key);
    }
    progress.recheckAccess();
    _events.add(DatabaseChange.groups);
  }

  @override
  void unlockGroup(LibraryKey key) {
    _check();
    if (!_protected.contains(key)) throw DatabaseFailure.invalid;
    progress.recheckAccess();
    if (_unlocked.add(key)) _events.add(DatabaseChange.groups);
  }

  bool failRelock = false;
  @override
  void relockGroups([LibraryKey? only]) {
    _check();
    if (failRelock) throw DatabaseFailure.storage;
    if (only == null) {
      _unlocked.clear();
    } else {
      _unlocked.remove(only);
    }
    progress.recheckAccess();
    _events.add(DatabaseChange.groups);
  }

  bool _allowed(LibraryKind kind, ListingRow row) =>
      !_resetPending &&
      row.groups.every(
        (id) => groupAccess(LibraryKey(kind, id)) != GroupAccess.locked,
      );
  @override
  bool canAccessListing(LibraryKey key) {
    _check();
    return _rows[key.kind]?.any(
          (row) => row.id == key.id && _allowed(key.kind, row),
        ) ??
        false;
  }

  final _episodes = <(String, String), SeriesCache>{};
  @override
  bool visibleSeries(String id, String title) => _visible(
    LibraryPage(
      LibraryKind.series,
      includeHidden: isSaved(LibraryKey(LibraryKind.series, id)),
    ),
  ).any((row) => row.id == id && row.title == title);
  @override
  SeriesCache? seriesDetails(String id, String title) =>
      visibleSeries(id, title) ? _episodes[(id, title)] : null;
  @override
  void cacheEpisodes(
    String id,
    String title,
    List<EpisodeRow> rows, {
    TitleExtras? extras,
  }) {
    if (!visibleSeries(id, title) ||
        rows.map((row) => row.id).toSet().length != rows.length)
      throw DatabaseFailure.invalid;
    _episodes[(id, title)] = (
      rows: List<EpisodeRow>.unmodifiable(rows),
      extras: extras,
    );
    progress.recheckAccess();
    _events.add(DatabaseChange.progress);
  }

  final _extras = <(String, String), TitleExtras>{};
  @override
  bool visibleMovie(String id, String title) => _visible(
    LibraryPage(
      LibraryKind.movies,
      includeHidden: isSaved(LibraryKey(LibraryKind.movies, id)),
    ),
  ).any((row) => row.id == id && row.title == title);
  @override
  TitleExtras? movieExtras(String id, String title) =>
      visibleMovie(id, title) ? _extras[(id, title)] : null;
  @override
  void cacheMovie(String id, String title, TitleExtras extras) {
    if (!visibleMovie(id, title)) throw DatabaseFailure.invalid;
    _extras[(id, title)] = extras;
    // Continue Watching includes the cached movie rating.
    _events.add(DatabaseChange.progress);
  }

  GuideLoad? _guide;
  final _schedules = <GuideSource, List<GuideEntry>>{};
  final _times = <GuideSource, DateTime>{};
  final _mappings = <String, GuideSettings>{};
  int _provider = 0, _extra = 0;
  @override
  GuideSettings? guideSettings(String liveId) {
    if (!canAccessListing(LibraryKey(LibraryKind.live, liveId))) return null;
    final setting = _mappings[liveId];
    return GuideSettings(
      manual: setting?.manual,
      channel: setting?.channel ?? 0,
      provider: _provider,
      extra: _extra,
    );
  }

  @override
  void saveGuideSettings(String liveId, GuideSettings settings) {
    if (guideSettings(liveId) == null) throw DatabaseFailure.invalid;
    settings.validate();
    _mappings[liveId] = settings;
    _provider = settings.provider;
    _extra = settings.extra;
    _events.add(DatabaseChange.guide);
  }

  bool _visibleStation(GuideSource source, String channel) =>
      !_resetPending &&
      !(_rows[LibraryKind.live] ?? const <ListingRow>[]).any(
        (row) =>
            (row.guideId == channel ||
                _mappings[row.id]?.manual == (source: source, id: channel)) &&
            !_allowed(LibraryKind.live, row),
      );

  @override
  List<StationMatch> findStations(String query, int offset) {
    _check();
    if (offset < 0 || query.length > 1024) throw DatabaseFailure.invalid;
    final matches =
        <StationMatch>[
          for (final source in GuideSource.values.reversed)
            for (final item
                in (_schedules[source] ?? const <GuideEntry>[])
                    .whereType<GuideStation>())
              if (hasStation(source, item.channel) &&
                  (item.channel.toLowerCase().contains(query.toLowerCase()) ||
                      (item.name ?? '').toLowerCase().contains(
                        query.toLowerCase(),
                      )))
                (key: (source: source, id: item.channel), name: item.name),
        ]..sort(
          (a, b) => a.key.source == b.key.source
              ? a.key.id.compareTo(b.key.id)
              : a.key.source.name.compareTo(b.key.source.name),
        );
    return matches.skip(offset).take(6).toList();
  }

  @override
  String? guideIdFor(String liveId) {
    _check();
    if (!canAccessListing(LibraryKey(LibraryKind.live, liveId))) return null;
    final rows = _rows[LibraryKind.live] ?? const <ListingRow>[];
    final id = rows.where((row) => row.id == liveId).firstOrNull?.guideId;
    return id != null && rows.where((row) => row.guideId == id).length == 1
        ? id
        : null;
  }

  @override
  BatchLoad<GuideEntry> beginGuideLoad(GuideSource source) =>
      beginGuide(source);
  @override
  GuideLoad beginGuide(GuideSource source) {
    _check();
    if (_guide != null) throw DatabaseFailure.busy;
    final stage = <GuideEntry>[];
    return _guide = GuideLoad(
      stage.addAll,
      (time) {
        _schedules[source] = stage;
        _times[source] = time;
        _guide = null;
        _events.add(DatabaseChange.guide);
      },
      () {
        _guide = null;
      },
    );
  }

  @override
  DateTime? guideSuccess(GuideSource source) {
    _check();
    return _times[source];
  }

  @override
  bool hasStation(GuideSource source, String channel) {
    _check();
    if (!_visibleStation(source, channel)) return false;
    return (_schedules[source] ?? const <GuideEntry>[])
            .whereType<GuideStation>()
            .where((s) => s.channel == channel)
            .length ==
        1;
  }

  @override
  void removeExtraGuide() {
    _check();
    if (_guide != null) throw DatabaseFailure.busy;
    _times.remove(GuideSource.extra);
    _schedules.remove(GuideSource.extra);
    _mappings.updateAll(
      (_, setting) => setting.manual?.source == GuideSource.extra
          ? GuideSettings(channel: setting.channel)
          : setting,
    );
    _events.add(DatabaseChange.guide);
  }

  @override
  List<GuideInterval> programmes(GuideWindow window) {
    _check();
    if (_resetPending ||
        (_rows[LibraryKind.live] ?? const <ListingRow>[]).any(
          (row) =>
              row.guideId == window.channel && !_allowed(LibraryKind.live, row),
        ))
      return const [];
    final entries = _schedules[window.source] ?? const <GuideEntry>[];
    if (!hasStation(window.source, window.channel)) return const [];
    final result =
        entries
            .whereType<GuideInterval>()
            .where(
              (entry) =>
                  entry.channel == window.channel &&
                  entry.start.isBefore(window.end) &&
                  entry.end.isAfter(window.start),
            )
            .indexed
            .toList()
          ..sort((a, b) {
            final order = a.$2.start.compareTo(b.$2.start);
            return order == 0 ? a.$1.compareTo(b.$1) : order;
          });
    return List.unmodifiable(result.take(window.limit).map((item) => item.$2));
  }

  final _favourites = <LibraryKey>{};
  final _published = <LibraryKind, DateTime?>{};
  @override
  DateTime? lastSuccess(LibraryKind kind) {
    _check();
    return _published[kind];
  }

  @override
  bool containsListing(LibraryKey key) {
    _check();
    return _visible(LibraryPage(key.kind, includeHidden: isSaved(key)))
        .any((item) => item.id == key.id);
  }

  final _video = <String, ChannelVideo>{};
  @override
  Map<String, ChannelVideo> channelVideos(Set<String> ids) {
    _check();
    if (ids.length > ChannelPage.maximum) throw DatabaseFailure.invalid;
    return {
      for (final id in ids)
        if (_video.containsKey(id) &&
            containsListing(LibraryKey(LibraryKind.live, id)))
          id: _video[id]!,
    };
  }

  @override
  void observeChannel(String id, ChannelVideo video) {
    validateChannelVideo(video);
    if (!containsListing(LibraryKey(LibraryKind.live, id)) ||
        _video[id] == video)
      return;
    _video[id] = video;
    _events.add(DatabaseChange.guide);
  }

  @override
  bool isSaved(LibraryKey key) {
    _check();
    return _favourites.contains(key);
  }

  final _rows = <LibraryKind, List<ListingRow>>{};
  final _groups = <LibraryKind, List<GroupRow>>{};
  SectionTransaction? _pending;

  @override
  int? count(LibraryKind kind) {
    _check();
    return _rows[kind]?.length;
  }

  final _order = <LibraryKind, List<String>>{};
  final _hidden = <LibraryKey>{};

  void _append(LibraryKind kind) {
    final order = _order[kind];
    if (order == null) return;
    final known = order.toSet();
    for (final row in _groups[kind] ?? const <GroupRow>[]) {
      if (known.add(row.id)) order.add(row.id);
    }
  }

  Iterable<GroupRow> _ordered(LibraryKind kind, bool includeHidden) sync* {
    _check();
    final rows = {
      for (final row in _groups[kind] ?? const <GroupRow>[]) row.id: row,
    };
    for (final id in _order[kind] ?? rows.keys) {
      final row = rows[id];
      if (row == null) continue;
      final hidden = _hidden.contains(LibraryKey(kind, id));
      if (!hidden ||
          includeHidden ||
          groupAccess(LibraryKey(kind, id)) == GroupAccess.locked)
        yield GroupRow(id, row.title, hidden: hidden);
    }
  }

  @override
  List<GroupRow> groups(LibraryPage page) => List.unmodifiable(
    _ordered(page.kind, page.includeHidden).skip(page.offset).take(page.limit),
  );

  bool failGroupIndex = false;
  @override
  int? groupIndex(LibraryKey key, {required bool includeHidden}) {
    if (failGroupIndex) throw DatabaseFailure.busy;
    final i = _ordered(
      key.kind,
      includeHidden,
    ).map((g) => g.id).toList().indexOf(key.id);
    return i < 0 ? null : i;
  }

  @override
  void changeGroup(LibraryKey key, GroupChange change) {
    final kind = key.kind;
    final rows = _ordered(kind, true).map((g) => g.id).toList();
    final index = rows.indexOf(key.id);
    if (index < 0) throw DatabaseFailure.invalid;
    final order = _order.putIfAbsent(kind, () => rows.toList());
    switch (change) {
      case GroupChange.up || GroupChange.down:
        final other = rows.elementAtOrNull(
          index + (change == GroupChange.up ? -1 : 1),
        );
        if (other == null) return;
        final i = order.indexOf(key.id), j = order.indexOf(other);
        order[i] = other;
        order[j] = key.id;
      case GroupChange.hide:
        _hidden.add(key);
        progress.recheckAccess();
      case GroupChange.restore:
        _hidden.remove(key);
    }
    _events.add(DatabaseChange.groups);
  }

  @override
  void resetGroups(LibraryKind kind) {
    _check();
    _hidden.removeWhere((key) => key.kind == kind);
    _order.remove(kind);
    _events.add(DatabaseChange.groups);
  }

  Iterable<ListingRow> _visible(LibraryPage page) {
    _check();
    final kind = page.kind;
    return (_rows[kind] ?? const <ListingRow>[]).where((row) {
      if (!_allowed(kind, row)) return false;
      if (page.group == LibraryPage.favourites)
        return _favourites.contains(LibraryKey(kind, row.id));
      if (page.group case final String id) {
        return row.groups.contains(id) &&
            (page.includeHidden || !_hidden.contains(LibraryKey(kind, id)));
      }
      return page.includeHidden ||
          row.groups.isEmpty ||
          row.groups.any((id) => !_hidden.contains(LibraryKey(kind, id)));
    });
  }

  @override
  int? visibleCount(LibraryKind kind, {String? group}) => count(kind) == null
      ? null
      : _visible(LibraryPage(kind, group: group)).length;

  @override
  late final LibrarySearchIndex search = _MemorySearch(this);

  @override
  List<GroupRow> channelGroups(
    String id, {
    required int offset,
    required int limit,
  }) {
    const kind = LibraryKind.live;
    final page = LibraryPage(kind, offset: offset, limit: limit);
    final memberships = _visible(page)
        .where((row) => row.id == id)
        .firstOrNull
        ?.groups;
    if (memberships == null) return const [];
    return List.unmodifiable(
      _ordered(kind, false)
          .where((row) => !row.hidden && memberships.contains(row.id))
          .skip(offset)
          .take(limit),
    );
  }

  @override
  int? channelIndex(String id, String group) {
    const kind = LibraryKind.live;
    if (group != LibraryPage.favourites &&
        !_ordered(kind, false).any((row) => row.id == group && !row.hidden))
      return null;
    final index = _visible(LibraryPage(kind, group: group))
        .toList()
        .indexWhere((row) => row.id == id);
    return index < 0 ? null : index;
  }

  @override
  ChannelLabel? liveChannel(String id, LiveLookup lookup, {String? group}) =>
      _liveChannel(this, id, lookup, group);

  @override
  List<ListingRow> listings(LibraryPage page) =>
      List.unmodifiable(_visible(page).skip(page.offset).take(page.limit));

  void _check() {
    if (_events.isClosed) throw DatabaseFailure.closed;
  }

  @override
  Stream<DatabaseChange> get changes => _events.stream;

  @override
  List<ChannelView> channels(ChannelPage page) {
    _check();
    final rows =
        (_rows[LibraryKind.live] ?? const <ListingRow>[])
            .where(
              (row) =>
                  _allowed(LibraryKind.live, row) &&
                  (row.numericId ?? 0) > (page.after?.value ?? 0) &&
                  (page.group == null ||
                      (page.group!.value == 0 && row.groups.isEmpty) ||
                      row.groups.contains(page.group!.value.toString())),
            )
            .toList()
          ..sort((a, b) => a.numericId!.compareTo(b.numericId!));
    return List<ChannelView>.unmodifiable(
      rows.take(page.limit).map((row) {
        final primary =
            int.tryParse(row.groups.firstOrNull ?? "", radix: 10) ?? 0;
        final group =
            page.group ??
            (primary == 0
                ? const ChannelGroupId.ungrouped()
                : ChannelGroupId(primary));
        final id = ChannelId(row.numericId!);
        return (
          channel: ChannelRecord(id, group, row.title),
          favourite: isSaved(LibraryKey(LibraryKind.live, row.id)),
        );
      }),
    );
  }

  @override
  CatalogueTransaction beginCatalogue() =>
      channelImport(beginSection(LibraryKind.live));

  @override
  SectionLoad beginLoad(LibraryKind kind) => beginSection(kind);

  @override
  SectionTransaction beginSection(LibraryKind kind) {
    _check();
    if (_pending != null) throw DatabaseFailure.busy;
    final listings = <String, ListingRow>{};
    final groups = <String, GroupRow>{};
    return _pending = SectionTransaction(
      stage: (batch) {
        for (final row in batch) {
          switch (row) {
            case ListingRow():
              if (listings.containsKey(row.id)) throw DatabaseFailure.invalid;
              listings[row.id] = row;
            case GroupRow():
              if (groups.containsKey(row.id)) throw DatabaseFailure.invalid;
              groups[row.id] = row;
          }
        }
      },
      publish: (success) {
        _published[kind] = success;
        if (kind != LibraryKind.live) {
          for (final id in listings.keys) {
            _firstSeen[LibraryKey(kind, id)] ??=
                success?.millisecondsSinceEpoch ?? 0;
          }
        }
        _rows[kind] = listings.values.toList();
        if (kind == LibraryKind.series)
          _episodes.removeWhere((key, _) => listings[key.$1]?.title != key.$2);
        if (kind == LibraryKind.movies)
          _extras.removeWhere((key, _) => listings[key.$1]?.title != key.$2);
        _groups[kind] = groups.values.toList();
        _append(kind);
        _pending = null;
        progress.recheckAccess();
        _events.add(DatabaseChange.catalogue);
      },
      discard: () {
        _pending = null;
      },
    );
  }

  @override
  void setFavourite(ChannelId id, {required bool enabled}) =>
      save(LibraryKey(LibraryKind.live, id.value.toString()), enabled: enabled);
  @override
  void save(LibraryKey id, {required bool enabled}) {
    _check();
    if (enabled ? _favourites.add(id) : _favourites.remove(id)) {
      if (!enabled) progress.recheckAccess();
      _events.add(DatabaseChange.favourites);
    }
  }

  @override
  void reset({bool keepPending = false}) {
    _check();
    _guide?.rollback();
    _pending?.rollback();
    _protected.clear();
    _unlocked.clear();
    _attempts = (failures: 0, retryAfter: null);
    _resetPending = keepPending;
    _mappings.clear();
    _provider = _extra = 0;
    _schedules.clear();
    _times.clear();
    _rows.clear();
    _extras.clear();
    _episodes.clear();
    _published.clear();
    _firstSeen.clear();
    _groups.clear();
    _order.clear();
    _hidden.clear();
    progress.invalidate();
    _progress.clear();
    _offsets.clear();
    _choices.clear();
    _bindings.clear();
    _video.clear();
    _favourites.clear();
    _events.add(DatabaseChange.reset);
  }

  @override
  void close() {
    if (_events.isClosed) return;
    _guide?.rollback();
    _pending?.rollback();
    progress.invalidate();
    _events.close();
  }
}

void databaseContract(LocalDatabase Function() open) {
  _homeContract(open);
  _subtitleOffsetContract(open);
  _searchContract(open);

  _channelSwitchingContract(open);
  group('on-demand progress', () {
    final movie = ProgressKey.movie('1');
    final episode = ProgressKey.episode('1', '1');
    final now = DateTime.utc(2027);
    final checkpoint = WatchProgress.resume(
      const Duration(seconds: 12, microseconds: 345),
      now,
    );
    void seed(LocalDatabase db) {
      for (final kind in LibraryKind.values) {
        db.beginSection(kind)
          ..stage([
            GroupRow('g', 'Group'),
            ListingRow('1', 'Shared', groups: ['g']),
            ListingRow('2', 'Shared'),
          ])
          ..commit();
      }
      for (final id in ['1', '2']) {
        db.cacheEpisodes(id, 'Shared', [
          EpisodeRow('1', 'Shared'),
          EpisodeRow('2', 'Shared'),
        ]);
      }
    }

    test(
      'track choices follow access, ownership, episode and account boundaries',
      () {
        final db = open();
        seed(db);
        final store = db.progress;
        const tracks = (audio: '37', subtitle: 'off');
        final value = WatchProgress.resume(
          const Duration(seconds: 12),
          now,
          tracks: tracks,
        );
        final writer = store.begin(episode);
        expect(writer.save(value), isTrue);
        expect(store.read(episode)!.tracks, tracks);
        expect(store.read(movie), isNull);
        expect(store.read(ProgressKey.episode('1', '2')), isNull);
        expect(store.read(ProgressKey.episode('2', '1')), isNull);
        final group = LibraryKey(LibraryKind.series, 'g');
        db.setProtected(group, enabled: true);
        expect(store.read(episode), isNull);
        db.unlockGroup(group);
        expect(writer.save(value), isFalse);
        expect(store.read(episode)!.tracks, tracks);
        db.reset();
        seed(db);
        expect(store.read(episode), isNull);
        expect(
          () => WatchProgress.resume(
            const Duration(seconds: 1),
            now,
            tracks: (audio: 'private-tag', subtitle: null),
          ),
          throwsA(DatabaseFailure.invalid),
        );
      },
    );

    test(
      'live IDs cannot satisfy movie access and saved items never bypass locks',
      () {
        final db = open();
        db.beginSection(LibraryKind.live)
          ..stage([ListingRow('1', 'Shared')])
          ..commit();
        final store = db.progress;
        expect(() => store.begin(movie), throwsA(DatabaseFailure.invalid));
        expect(store.markWatched(movie, now), isFalse);
        seed(db);
        final group = LibraryKey(LibraryKind.movies, 'g');
        store.begin(movie).save(checkpoint);
        db.changeGroup(group, GroupChange.hide);
        expect(store.read(movie), isNull);
        db.save(movie.listing, enabled: true);
        expect(store.read(movie)!.position, checkpoint.position);
        db.setProtected(group, enabled: true);
        expect(store.read(movie), isNull);
        expect(store.markWatched(movie, null), isFalse);
      },
    );

    for (final background in [false, true]) {
      test(
        'refresh into a locked group revokes the old writer, background=$background',
        () async {
          final db = open();
          seed(db);
          final store = db.progress;
          const kind = LibraryKind.movies;
          final group = LibraryKey(kind, 'g');
          db.setProtected(group, enabled: true);
          final key = ProgressKey.movie('2');
          final writer = store.begin(key);
          expect(writer.save(checkpoint), isTrue);
          final tx = background ? db.beginLoad(kind) : db.beginSection(kind);
          await tx.add([
            GroupRow('g', 'Group'),
            ListingRow('2', 'Shared', groups: ['g']),
          ]);
          await tx.finish();
          expect(store.read(key), isNull);
          db.unlockGroup(group);
          expect(writer.save(WatchProgress.watched(now)), isFalse);
          expect(store.read(key)!.position, checkpoint.position);
          expect(store.begin(key).save(WatchProgress.watched(now)), isTrue);
        },
      );
    }

    test('a later refresh cannot resurrect the writer after an omission', () {
      final db = open();
      seed(db);
      final writer = db.progress.begin(movie);
      db.beginSection(LibraryKind.movies).commit();
      seed(db);
      expect(writer.save(checkpoint), isFalse);
    });

    test('movie and series-scoped episodes use typed IDs, never titles', () {
      final db = open();
      seed(db);
      final store = db.progress;
      final first = store.begin(movie);
      expect(first.save(checkpoint), isTrue);
      final next = store.begin(episode);
      expect(first.save(WatchProgress.watched(now)), isFalse);
      expect(next.save(WatchProgress.watched(now)), isTrue);
      expect(next.save(checkpoint), isFalse);
      expect(store.read(ProgressKey.movie('1'))!.position, checkpoint.position);
      expect(store.read(ProgressKey.movie('2')), isNull);
      expect(store.read(ProgressKey.episode('1', '1'))!.watched, isTrue);
      expect(store.read(ProgressKey.episode('1', '2')), isNull);
      expect(store.read(ProgressKey.episode('2', '1')), isNull);
      expect(
        () => store.begin(ProgressKey.episode('1', '3')),
        throwsA(DatabaseFailure.invalid),
      );
      expect(
        () => ProgressKey.episode('1', ''),
        throwsA(DatabaseFailure.invalid),
      );
      expect(
        () => ProgressKey.movie('bad/id'),
        throwsA(DatabaseFailure.invalid),
      );
      expect(
        () => WatchProgress.resume(Duration.zero, now),
        throwsA(DatabaseFailure.invalid),
      );
    });

    test('only committed movie details refresh unfinished titles', () async {
      final db = open();
      seed(db);
      db.progress.begin(movie).save(checkpoint);
      final changes = <(DatabaseChange, String?)>[];
      final subscription = db.changes.listen((event) {
        changes.add((event, db.unfinishedTitles(1).single.rating));
      });
      addTearDown(subscription.cancel);

      db.cacheMovie('1', 'Shared', TitleExtras(rating: '8.4'));
      await Future<void>.delayed(Duration.zero);
      expect(changes, [(DatabaseChange.progress, '8.4')]);
      expect(
        () => db.cacheMovie('1', 'Replaced', TitleExtras(rating: '5')),
        throwsA(DatabaseFailure.invalid),
      );
      await Future<void>.delayed(Duration.zero);
      expect(changes, [(DatabaseChange.progress, '8.4')]);
      expect(db.progress.read(movie)!.position, checkpoint.position);
    });

    test(
      'restart and manual marks revoke old writes and notify after commits',
      () async {
        final db = open();
        seed(db);
        final store = db.progress;
        final events = <DatabaseChange>[];
        final sub = db.changes.listen(events.add);
        addTearDown(sub.cancel);
        final prior = store.begin(movie);
        prior.save(checkpoint);
        final current = store.begin(movie, restart: true);
        expect(store.read(movie), isNull);
        expect(prior.save(checkpoint), isFalse);
        expect(store.markWatched(episode, now), isTrue);
        expect(current.save(checkpoint), isTrue);
        expect(store.markWatched(movie, now), isTrue);
        expect(current.save(checkpoint), isFalse);
        expect(store.read(movie)!.position, isNull);
        expect(store.markWatched(movie, null), isTrue);
        expect(store.read(movie), isNull);
        expect(store.markWatched(movie, null), isTrue);
        final stopped = store.begin(movie)..close();
        expect(stopped.save(checkpoint), isFalse);
        await Future<void>.delayed(Duration.zero);
        expect(events, List.filled(6, DatabaseChange.progress));
      },
    );

    test(
      'locked, missing and uncached records stay dormant until accessible',
      () {
        final db = open();
        seed(db);
        final store = db.progress;
        const kind = LibraryKind.series;
        final group = LibraryKey(kind, 'g');
        final writer = store.begin(episode);
        writer.save(checkpoint);
        db.setProtected(group, enabled: true);
        expect(store.read(episode), isNull);
        expect(store.markWatched(episode, null), isFalse);
        expect(
          () => store.begin(episode, restart: true),
          throwsA(DatabaseFailure.invalid),
        );
        db.unlockGroup(group);
        expect(writer.save(WatchProgress.watched(now)), isFalse);
        final unlocked = store.begin(episode);
        db.relockGroups();
        db.unlockGroup(group);
        expect(unlocked.save(WatchProgress.watched(now)), isFalse);
        expect(store.read(episode)!.position, checkpoint.position);
        db.beginSection(kind).commit();
        expect(store.read(episode), isNull);
        db.beginSection(kind)
          ..stage([ListingRow('1', 'Renamed')])
          ..commit();
        expect(store.read(episode), isNull);
        db.cacheEpisodes('1', 'Renamed', [EpisodeRow('1', 'Updated')]);
        expect(store.read(episode)!.position, checkpoint.position);
      },
    );

    test(
      'reset and close revoke all outstanding writes across account changes',
      () {
        final db = open();
        seed(db);
        final store = db.progress;
        final prior = store.begin(movie);
        prior.save(checkpoint);
        db.markResetPending();
        expect(store.read(movie), isNull);
        expect(prior.save(checkpoint), isFalse);
        db.reset();
        seed(db);
        expect(store.read(movie), isNull);
        expect(prior.save(checkpoint), isFalse);
        final active = store.begin(movie);
        db.close();
        expect(active.save(checkpoint), isFalse);
        expect(() => store.read(movie), throwsA(DatabaseFailure.closed));
      },
    );
  });
  test(
    'channel video follows accessible stable IDs and clears on reset',
    () async {
      final db = open();
      const live = LibraryKind.live;
      final group = LibraryKey(live, '9');
      void publish(String title) {
        db.beginSection(live)
          ..stage([
            GroupRow('9', 'Group'),
            ListingRow('1', title, groups: ['9']),
            ListingRow('2', title),
          ])
          ..commit();
      }

      publish('Same');
      const format = (
        codec: ChannelCodec.hevc,
        width: 3840,
        height: 2160,
        fps: 59.94,
      );
      final events = <DatabaseChange>[];
      final sub = db.changes.listen(events.add);
      db.observeChannel('1', format);
      db.observeChannel('1', format);
      await Future<void>.delayed(Duration.zero);
      expect(events, [DatabaseChange.guide]);
      await sub.cancel();
      publish('Changed');
      db.save(LibraryKey(live, '1'), enabled: true);
      expect(db.channelVideos({'1', '2'}), {'1': format});
      db.setProtected(group, enabled: true);
      expect(db.channelVideos({'1'}), isEmpty);
      const partial = (codec: null, width: 1280, height: 720, fps: null);
      db.observeChannel('1', partial);
      db.unlockGroup(group);
      expect(db.channelVideos({'1'})['1'], format);
      db.observeChannel('1', partial);
      expect(db.channelVideos({'1'})['1'], partial);
      db.reset();
      publish('Same');
      expect(db.channelVideos({'1'}), isEmpty);
    },
  );

  test('mapping, paging, protection, source offsets and account reset', () {
    final db = open();
    const live = LibraryKind.live, feed = GuideSource.extra;
    final key = LibraryKey(live, '4');
    final start = DateTime.utc(2027);
    db.beginSection(live)
      ..stage([
        GroupRow('4', 'Group'),
        ListingRow('1', 'One', groups: ['4']),
        ListingRow('2', 'Two'),
      ])
      ..commit();
    db.beginGuide(feed)
      ..stage([
        for (int i = 0; i < 8; i++) GuideStation('id$i', 'Regional $i'),
        GuideInterval(
          'id1',
          start,
          start.add(const Duration(hours: 1)),
          'Report',
        ),
      ])
      ..commit(start);
    expect(db.findStations('region', 0), hasLength(6));
    expect(db.findStations('region', 6), hasLength(2));
    expect(db.findStations('ID1', 0).single.name, 'Regional 1');
    const value = GuideSettings(
      manual: (source: feed, id: 'id1'),
      provider: -5,
      extra: 60,
      channel: -15,
    );
    db.saveGuideSettings('1', value);
    expect(db.guideSettings('2')!.extra, 60);
    expect(db.guideSettings('2')!.channel, 0);
    db.setProtected(key, enabled: true);
    db.relockGroups();
    expect(db.guideSettings('1'), isNull);
    expect(
      () => db.saveGuideSettings('1', value),
      throwsA(DatabaseFailure.invalid),
    );
    expect(db.findStations('id1', 0), isEmpty);
    expect(db.hasStation(feed, 'id1'), isFalse);
    db.unlockGroup(key);
    expect(db.guideSettings('1')!.manual, value.manual);
    expect(db.findStations('id1', 0), hasLength(1));
    db.reset();
    db.beginSection(live)
      ..stage([ListingRow('1', 'New')])
      ..commit();
    expect(db.guideSettings('1')!.manual, isNull);
    expect(db.guideSettings('1')!.extra, 0);
  });

  test(
    'episode metadata respects series identity, relock, replacement and reset',
    () {
      final db = open();
      const kind = LibraryKind.series;
      final group = LibraryKey(kind, 'g');
      void publish(String title) {
        db.beginSection(kind)
          ..stage([
            GroupRow('g', 'Shows'),
            ListingRow('1', title, groups: ['g']),
            ListingRow('2', title),
          ])
          ..commit();
      }

      publish('Same');
      final row = EpisodeRow(
        '4',
        'Episode',
        season: 0,
        number: 1,
        format: 'mkv',
      );
      db.cacheEpisodes('1', 'Same', [row]);
      expect(db.seriesDetails('2', 'Same'), isNull);
      expect(
        () => db.cacheEpisodes('1', 'Same', [row, row]),
        throwsA(DatabaseFailure.invalid),
      );
      db.setProtected(group, enabled: true);
      expect(db.seriesDetails('1', 'Same'), isNull);
      expect(
        () => db.cacheEpisodes('1', 'Same', []),
        throwsA(DatabaseFailure.invalid),
      );
      db.unlockGroup(group);
      expect(db.seriesDetails('1', 'Same')?.rows.single.format, 'mkv');
      publish('Changed');
      publish('Same');
      expect(db.seriesDetails('1', 'Same'), isNull);
      db.cacheEpisodes('1', 'Same', []);
      expect(db.seriesDetails('1', 'Same')?.rows, isEmpty);
      db.reset();
      expect(db.visibleSeries('1', 'Same'), isFalse);
    },
  );

  test('movie details follow identity, relock, replacement and reset', () {
    final db = open();
    const kind = LibraryKind.movies;
    final group = LibraryKey(kind, 'g');
    void publish(String title) {
      db.beginSection(kind)
        ..stage([
          GroupRow('g', 'Films'),
          ListingRow('1', title, groups: ['g']),
          ListingRow('2', title),
        ])
        ..commit();
    }

    publish('Same');
    final extras = TitleExtras(summary: 'Sample', duration: '1h');
    db.cacheMovie('1', 'Same', extras);
    expect(db.movieExtras('2', 'Same'), isNull);
    db.setProtected(group, enabled: true);
    expect(db.movieExtras('1', 'Same'), isNull);
    expect(
      () => db.cacheMovie('1', 'Same', extras),
      throwsA(DatabaseFailure.invalid),
    );
    db.unlockGroup(group);
    expect(db.movieExtras('1', 'Same')?.summary, 'Sample');
    publish('Changed');
    publish('Same');
    expect(db.movieExtras('1', 'Same'), isNull);
    db.reset();
    expect(db.visibleMovie('1', 'Same'), isFalse);
  });

  late LocalDatabase db;
  late List<DatabaseChange> events;
  ChannelBatch batch(List<int> ids) => ChannelBatch(
    ids.map(
      (n) => ChannelRecord(
        ChannelId(n),
        ChannelGroupId(n.isEven ? 2 : 1),
        'Channel $n',
      ),
    ),
  );
  List<int> ids([ChannelPage? page]) => db
      .channels(page ?? ChannelPage(limit: 10))
      .map((view) => view.channel.id.value)
      .toList();
  void publish(List<int> values) => db.beginCatalogue()
    ..stage(batch(values))
    ..commit();

  setUp(() {
    db = open();
    addTearDown(db.close);
    events = [];
    final subscription = db.changes.listen(events.add);
    addTearDown(subscription.cancel);
  });

  test('membership filtering precedes paging and retains all groups', () {
    const live = LibraryKind.live;
    db.beginSection(live)
      ..stage([
        GroupRow('news', 'News'),
        GroupRow('regional', 'Regional'),
        ListingRow('first', 'One'),
        ListingRow('next', 'Two', groups: ['news']),
        ListingRow('last', 'Three', groups: ['news', 'regional']),
      ])
      ..commit();
    final result = db.listings(
      LibraryPage(live, group: 'news', offset: 1, limit: 1),
    );
    expect(db.containsListing(LibraryKey(live, 'last')), isTrue);
    expect(db.containsListing(LibraryKey(LibraryKind.movies, 'last')), isFalse);
    expect(result.single.id, 'last');
    expect(result.single.groups, ['news', 'regional']);
    expect(db.listings(LibraryPage(live, group: 'other')), isEmpty);
    db.changeGroup(LibraryKey(live, 'news'), GroupChange.hide);
    expect(db.containsListing(LibraryKey(live, 'next')), isFalse);
    expect(db.containsListing(LibraryKey(live, 'last')), isTrue);
    db.changeGroup(LibraryKey(live, 'regional'), GroupChange.hide);
    expect(db.containsListing(LibraryKey(live, 'last')), isFalse);
  });

  test(
    'typed group ranks survive shuffle, dormancy, append and reset',
    () async {
      const movie = LibraryKind.movies;
      void publish(LibraryKind kind, List<String> ids) => db.beginSection(kind)
        ..stage([for (final id in ids) GroupRow(id, 'Same name')])
        ..commit();
      List<String> ids(LibraryKind kind, {bool all = false}) => db
          .groups(LibraryPage(kind, includeHidden: all))
          .map((r) => r.id)
          .toList();
      for (final kind in LibraryKind.values) {
        publish(kind, ['a', 'b', 'c']);
      }
      final key = LibraryKey(movie, 'b');
      db.changeGroup(key, GroupChange.up);
      db.changeGroup(LibraryKey(movie, 'c'), GroupChange.hide);
      expect(ids(movie), ['b', 'a']);
      expect(db.groupIndex(key, includeHidden: false), 0);
      expect(
        db.groupIndex(LibraryKey(movie, 'c'), includeHidden: false),
        isNull,
      );
      expect(ids(LibraryKind.live), ['a', 'b', 'c']);
      expect(ids(LibraryKind.series), ['a', 'b', 'c']);
      publish(movie, ['a', 'd', 'e']);
      expect(ids(movie), ['a', 'd', 'e']);
      publish(movie, ['e', 'd', 'c', 'a', 'b', 'f']);
      expect(ids(movie, all: true), ['b', 'a', 'c', 'd', 'e', 'f']);
      expect(ids(movie), ['b', 'a', 'd', 'e', 'f']);
      db.changeGroup(LibraryKey(movie, 'c'), GroupChange.restore);
      db.changeGroup(key, GroupChange.down);
      expect(ids(movie), ['a', 'b', 'c', 'd', 'e', 'f']);
      db.resetGroups(movie);
      expect(ids(movie), ['e', 'd', 'c', 'a', 'b', 'f']);
      expect(
        () => db.changeGroup(LibraryKey(movie, 'missing'), GroupChange.hide),
        throwsA(DatabaseFailure.invalid),
      );
      db.reset();
      publish(movie, ['c', 'b', 'a']);
      expect(ids(movie), ['c', 'b', 'a']);
    },
  );

  test(
    'typed favourites filter before paging and never override locks',
    () async {
      final changes = <DatabaseChange>[];
      final subscription = db.changes
          .where((e) => e == DatabaseChange.favourites)
          .listen(changes.add);
      addTearDown(subscription.cancel);
      for (final kind in LibraryKind.values) {
        final item = LibraryKey(kind, '1');
        final group = LibraryKey(kind, 'g');
        final saved = LibraryPage(
          kind,
          group: LibraryPage.favourites,
          limit: 1,
        );
        db.beginSection(kind)
          ..stage([
            GroupRow('g', 'Hidden'),
            ListingRow('x', 'Other'),
            ListingRow('1', 'Shared', groups: ['g']),
            ListingRow('2', 'Next'),
          ])
          ..commit();
        expect(db.listings(saved), isEmpty);
        db.save(item, enabled: true);
        db.save(item, enabled: true);
        db.save(LibraryKey(kind, '2'), enabled: true);
        db.changeGroup(group, GroupChange.hide);
        expect(db.listings(saved).single.id, '1');
        expect(
          db
              .listings(
                LibraryPage(kind, group: LibraryPage.favourites, offset: 1),
              )
              .single
              .id,
          '2',
        );
        expect(db.visibleCount(kind, group: LibraryPage.favourites), 2);
        expect(db.containsListing(item), isTrue);
        expect(db.listings(LibraryPage(kind)).map((e) => e.id), ['x', '2']);
        if (kind == LibraryKind.movies)
          expect(db.visibleMovie('1', 'Shared'), isTrue);
        if (kind == LibraryKind.series)
          expect(db.visibleSeries('1', 'Shared'), isTrue);
        db.setProtected(group, enabled: true);
        expect(db.listings(saved).single.id, '2');
        expect(db.visibleCount(kind, group: LibraryPage.favourites), 1);
        expect(db.containsListing(item), isFalse);
        if (kind == LibraryKind.movies)
          expect(db.visibleMovie('1', 'Shared'), isFalse);
        if (kind == LibraryKind.series)
          expect(db.visibleSeries('1', 'Shared'), isFalse);
        db.unlockGroup(group);
        expect(db.listings(saved).single.id, '1');
        db.save(item, enabled: false);
        db.save(item, enabled: false);
        expect(db.containsListing(item), isFalse);
        expect(db.listings(saved).single.id, '2');
      }
      await Future<void>.delayed(Duration.zero);
      expect(changes, hasLength(9));
    },
  );

  test('apply membership and visibility before paging without changing saved or raw data', () async {
    const kind = LibraryKind.series;
    final tx = db.beginLoad(kind);
    await tx.add([
      GroupRow('a', 'Drama'),
      GroupRow('b', 'News'),
      ListingRow('1', 'First', groups: ['a']),
      ListingRow('2', 'Shared', groups: ['a', 'b']),
      ListingRow('3', 'Third', groups: ['b']),
      ListingRow('4', 'Ungrouped'),
    ]);
    await tx.finish();
    final saved = LibraryKey(kind, '1');
    db.save(saved, enabled: true);
    db.changeGroup(LibraryKey(kind, 'a'), GroupChange.hide);
    expect(db.visibleCount(kind), 3);
    expect(db.visibleCount(kind, group: 'a'), 0);
    expect(db.visibleCount(kind, group: 'b'), 2);
    expect(
      db.listings(LibraryPage(kind, group: 'b', limit: 1, offset: 1)).single.id,
      '3',
    );
    expect(db.listings(LibraryPage(kind, limit: 1)).single.groups, ['a', 'b']);
    expect(db.isSaved(saved), isTrue);
    expect(db.count(kind), 4);
    expect(db.listings(LibraryPage(kind, includeHidden: true)), hasLength(4));
    db.changeGroup(LibraryKey(kind, 'b'), GroupChange.hide);
    expect(db.listings(LibraryPage(kind)).single.id, '4');
    db.resetGroups(kind);
    expect(db.visibleCount(kind), 4);
  });

  for (final kind in LibraryKind.values) {
    test(
      'every locked membership blocks ${kind.name} before paging, even with hidden and refreshed groups',
      () {
        final a = LibraryKey(kind, '1'), b = LibraryKey(kind, '2');
        final item = LibraryKey(kind, '41');
        void publish(String name) {
          db.beginSection(kind)
            ..stage([
              GroupRow('1', name),
              GroupRow('2', 'Regional'),
              ListingRow('41', 'Shared', groups: ['1', '2'], guideId: 'guide'),
              ListingRow('42', 'First', groups: ['1']),
              ListingRow('43', 'Unrestricted'),
            ])
            ..commit();
        }

        publish('First');
        final now = DateTime.utc(2027);
        final end = now.add(const Duration(hours: 1));
        final window = GuideWindow(GuideSource.provider, 'guide', now, end);
        db.beginGuide(GuideSource.provider)
          ..stage([
            GuideStation('guide'),
            GuideInterval('guide', now, end, 'Report'),
          ])
          ..commit(now);
        db.save(item, enabled: true);
        db.setProtected(a, enabled: true);
        db.setProtected(b, enabled: true);
        expect(db.groups(LibraryPage(kind)).length, 2);
        expect(db.listings(LibraryPage(kind, limit: 1)).single.id, '43');
        expect(db.visibleCount(kind), 1);
        expect(db.containsListing(item), isFalse);
        expect(db.canAccessListing(item), isFalse);
        expect(
          db.listings(LibraryPage(kind, includeHidden: true, group: '2')),
          isEmpty,
        );
        if (kind == LibraryKind.live) {
          expect(db.guideIdFor('41'), isNull);
          expect(db.programmes(window), isEmpty);
          expect(
            db.channels(ChannelPage(limit: 1)).single.channel.id.value,
            43,
          );
        }
        db.unlockGroup(a);
        expect(db.visibleCount(kind), 2);
        expect(db.visibleCount(kind, group: '1'), 1);
        expect(db.canAccessListing(item), isFalse);
        db.changeGroup(b, GroupChange.hide);
        // A lock outranks the saved hidden preference until unlocked.
        expect(db.groups(LibraryPage(kind)).last.id, b.id);
        expect(db.groupIndex(b, includeHidden: false), 1);
        expect(db.listings(LibraryPage(kind, group: b.id)), isEmpty);
        db.unlockGroup(b);
        expect(db.groupIndex(b, includeHidden: false), isNull);
        expect(db.groups(LibraryPage(kind)).single.id, a.id);
        db.relockGroups(b);
        expect(db.groupIndex(b, includeHidden: false), 1);
        db.resetGroups(kind);
        publish('Renamed');
        expect(db.groupAccess(b), GroupAccess.locked);
        expect(db.canAccessListing(item), isFalse);
        db.unlockGroup(b);
        expect(db.containsListing(item), isTrue);
        expect(db.canAccessListing(item), isTrue);
        expect(db.isSaved(item), isTrue);
        if (kind == LibraryKind.live) {
          expect(db.guideIdFor('41'), 'guide');
          expect(db.programmes(window).single.title, 'Report');
        }
        db.relockGroups(a);
        expect(db.groupAccess(b), GroupAccess.unlocked);
        expect(db.canAccessListing(item), isFalse);
        db.setProtected(a, enabled: false);
        expect(db.canAccessListing(item), isTrue);
        db.relockGroups();
        expect(db.canAccessListing(item), isFalse);
        db.markResetPending();
        expect(db.visibleCount(kind), 0);
        db.reset(keepPending: true);
        expect(db.resetPending, isTrue);
        expect(db.count(kind), isNull);
        db.reset();
        expect(db.hasProtection, isFalse);
        expect(db.resetPending, isFalse);
        expect(db.pinAttempts.failures, 0);
        expect(db.count(kind), isNull);
      },
    );
  }

  test('extra station matching and removal are isolated from provider and catalogue', () async {
    final start = DateTime.utc(2026), end = start.add(const Duration(hours: 1));
    db.beginSection(LibraryKind.live)
      ..stage([ListingRow('1', 'First', guideId: 'a')])
      ..commit();
    for (final source in [GuideSource.provider, GuideSource.extra]) {
      final tx = db.beginGuideLoad(source);
      await tx.add([
        GuideStation('a'),
        GuideStation('dup'),
        GuideStation('dup'),
        GuideInterval('a', start, end, source.name),
      ]);
      await tx.finish(success: start);
      expect(db.hasStation(source, 'a'), isTrue);
      expect(db.hasStation(source, 'dup'), isFalse);
      expect(
        db.programmes(GuideWindow(source, 'a', start, end)).single.title,
        source.name,
      );
    }
    final pending = db.beginGuide(GuideSource.provider);
    expect(db.removeExtraGuide, throwsA(DatabaseFailure.busy));
    pending.rollback();
    expect(db.hasStation(GuideSource.extra, 'a'), isTrue);
    db.removeExtraGuide();
    expect(db.guideSuccess(GuideSource.extra), isNull);
    expect(db.hasStation(GuideSource.extra, 'a'), isFalse);
    expect(
      db.programmes(GuideWindow(GuideSource.extra, 'a', start, end)),
      isEmpty,
    );
    expect(db.guideSuccess(GuideSource.provider), start);
    expect(
      db
          .programmes(GuideWindow(GuideSource.provider, 'a', start, end))
          .single
          .title,
      'provider',
    );
    expect(db.guideIdFor('1'), 'a');
  });

  test('only unambiguous exact provider guide IDs can be assigned', () {
    db.beginSection(LibraryKind.live)
      ..stage([
        ListingRow('1', 'First', guideId: 'x'),
        ListingRow('2', 'Second', guideId: 'x'),
        ListingRow('3', 'Third', guideId: 'X'),
        ListingRow('4', 'Fourth'),
      ])
      ..commit();
    expect(db.guideIdFor('1'), isNull);
    expect(db.guideIdFor('2'), isNull);
    expect(db.guideIdFor('3'), 'X');
    expect(db.guideIdFor('4'), isNull);
    expect(db.guideIdFor('5'), isNull);
  });

  test(
    'guide background load rolls back, then publishes only at finish',
    () async {
      const source = GuideSource.provider;
      final start = DateTime.utc(2026);
      final end = start.add(const Duration(hours: 1));
      final rows = [GuideStation('a'), GuideInterval('a', start, end, 'Saved')];
      final draft = db.beginGuideLoad(source);
      await draft.add(rows);
      expect(db.guideSuccess(source), isNull);
      draft.rollback();
      final publish = db.beginGuideLoad(source);
      await publish.add(rows);
      await publish.finish(success: start);
      final next = db.beginGuideLoad(source);
      await next.add([GuideStation('a')]);
      await expectLater(
        next.finish(success: end),
        throwsA(DatabaseFailure.invalid),
      );
      expect(db.guideSuccess(source), start);
      expect(
        db.programmes(GuideWindow(source, 'a', start, end)).single.title,
        'Saved',
      );
    },
  );

  test(
    'guide staging, ambiguous IDs, bounded overlap, cancellation and reset',
    () async {
      const source = GuideSource.provider;
      final start = DateTime.utc(2026);
      final end = start.add(const Duration(hours: 1));
      final window = GuideWindow(source, 'a', start, end, limit: 1);
      db.beginGuide(source)
        ..stage([
          GuideStation('a'),
          GuideStation('b'),
          GuideStation('b'),
          GuideInterval('b', start, end, 'Ambiguous'),
          GuideInterval('c', start, end, 'Missing'),
          GuideInterval(
            'a',
            start.subtract(const Duration(hours: 1)),
            start,
            'Ended',
          ),
          GuideInterval('a', start, end, 'News'),
          GuideInterval('a', start, end, 'Weather'),
        ])
        ..commit(start);
      expect(db.programmes(window).single.title, 'News');
      for (final id in ['b', 'c']) {
        expect(db.programmes(GuideWindow(source, id, start, end)), isEmpty);
      }
      final aborted = db.beginGuide(source)..stage([GuideStation('d')]);
      expect(db.programmes(window).single.title, 'News');
      expect(() => aborted.commit(end), throwsA(DatabaseFailure.invalid));
      expect(db.guideSuccess(source), start);
      final active = db.beginGuide(source);
      db.reset();
      expect(() => active.commit(end), throwsA(DatabaseFailure.finished));
      expect(db.guideSuccess(source), isNull);
      expect(db.programmes(window), isEmpty);
      await Future<void>.delayed(Duration.zero);
      expect(events, [DatabaseChange.guide, DatabaseChange.reset]);
    },
  );
  test('namespaces, memberships, order, empty snapshots and reset', () async {
    for (final kind in LibraryKind.values) {
      expect(db.count(kind), isNull);
      final write = db.beginSection(kind);
      write.stage([
        GroupRow('6', 'First'),
        GroupRow('0', 'Second'),
        ListingRow('13', 'Same', groups: ['6', '0', '6'], year: '2020'),
      ]);
      expect(db.groups(LibraryPage(kind)), isEmpty);
      expect(db.listings(LibraryPage(kind)), isEmpty);
      write.stage([ListingRow('5', 'Same')]);
      write.commit();
      expect(db.count(kind), 2);
      expect(db.groups(LibraryPage(kind)).map((row) => row.id), ['6', '0']);
      expect(db.groups(LibraryPage(kind, offset: 1)).single.title, 'Second');
      final first = db.listings(LibraryPage(kind, limit: 1)).single;
      expect(first.id, '13');
      expect(first.groups, ['6', '0']);
      expect(first.year, '2020');
      expect(db.listings(LibraryPage(kind, offset: 1)).single.id, '5');
    }
    expect(
      ids(ChannelPage(limit: 10, group: const ChannelGroupId.ungrouped())),
      [5, 13],
    );
    db.beginSection(LibraryKind.movies).commit();
    expect(LibraryKind.values.map(db.count), [2, 0, 2]);
    expect(db.groups(LibraryPage(LibraryKind.movies)), isEmpty);
    await Future<void>.delayed(Duration.zero);
    expect(events, List.filled(4, DatabaseChange.catalogue));
    db.reset();
    expect(LibraryKind.values.map(db.count), everyElement(isNull));
  });

  test(
    'duplicate groups and oversized batches roll back the entire section',
    () {
      const kind = LibraryKind.series;
      db.beginSection(kind)
        ..stage([GroupRow('3', 'Local'), ListingRow('1', 'Local')])
        ..commit();
      for (final invalid in [
        [GroupRow('2', 'Duplicate')],
        List.generate(501, (i) => ListingRow((i + 1).toString(), 'Too many')),
      ]) {
        final tx = db.beginSection(kind)..stage([GroupRow('2', 'New')]);
        expect(() => tx.stage(invalid), throwsA(DatabaseFailure.invalid));
        expect(tx.commit, throwsA(DatabaseFailure.finished));
        expect(db.groups(LibraryPage(kind)).single.id, '3');
        expect(db.count(kind), 1);
      }
    },
  );

  test('opaque keys remain distinct from numeric IDs and zero in the legacy projection', () {
    const kind = LibraryKind.live;
    db.beginSection(kind)
      ..stage([
        GroupRow('local-west', 'West'),
        ListingRow('0', 'Zero'),
        ListingRow('9', 'Nine', groups: ['local-west']),
        ListingRow('station-9', 'West', groups: ['local-west']),
      ])
      ..commit();
    final rows = db.listings(LibraryPage(kind));
    expect(rows.map((r) => r.id), ['0', '9', 'station-9']);
    expect(rows.last.groups, ['local-west']);
    expect(ids(), [9]);
  });

  test('streamed batches publish only on finish, abort on reset and fail on duplicates', () async {
    const kind = LibraryKind.movies;
    final batch = [ListingRow('a', 'First')];
    final first = db.beginLoad(kind);
    await first.add(batch);
    expect(db.count(kind), isNull);
    expect(() => db.beginSection(kind), throwsA(DatabaseFailure.busy));
    expect(() => db.beginLoad(kind), throwsA(DatabaseFailure.busy));
    await first.finish();
    first.rollback();
    expect(db.count(kind), 1);
    final second = db.beginLoad(kind);
    await second.add(batch);
    await expectLater(second.add(batch), throwsA(DatabaseFailure.invalid));
    second.rollback();
    final last = db.beginLoad(kind);
    await last.add(batch);
    db.reset();
    await expectLater(last.finish(), throwsA(DatabaseFailure.finished));
    await Future<void>.delayed(Duration.zero);
    expect(db.count(kind), isNull);
    expect(events, [DatabaseChange.catalogue, DatabaseChange.reset]);
  });

  test('dates and saved items follow stable identity across swaps, absence and rollback', () async {
    const kind = LibraryKind.movies;
    final old = DateTime.utc(2026, 10, 2);
    final today = old.add(const Duration(days: 1));
    final film = LibraryKey(kind, '9');
    db.beginSection(kind)
      ..stage([ListingRow('9', 'First'), ListingRow('2', 'Second')])
      ..commit(success: old);
    db.save(film, enabled: true);
    expect(db.isSaved(LibraryKey(LibraryKind.live, '9')), isFalse);
    final tx = db.beginLoad(kind);
    await tx.add([ListingRow('2', 'Second'), ListingRow('9', 'Renamed')]);
    expect(db.lastSuccess(kind), old);
    expect(db.listings(LibraryPage(kind)).first.title, 'First');
    await tx.finish(success: today);
    expect(db.lastSuccess(kind), today);
    expect(db.listings(LibraryPage(kind)).last.title, 'Renamed');
    expect(db.isSaved(LibraryKey(kind, '9')), isTrue);
    final rejected = db.beginLoad(kind);
    await rejected.add([ListingRow('1', 'Never')]);
    rejected.rollback();
    expect(db.lastSuccess(kind), today);
    db.beginSection(kind)
      ..stage([ListingRow('2', 'Second')])
      ..commit(success: today);
    expect(db.isSaved(film), isTrue);
    db.beginSection(kind)
      ..stage([ListingRow('9', 'Return')])
      ..commit(success: today);
    expect(db.isSaved(film), isTrue);
    db.reset();
    expect(db.lastSuccess(kind), isNull);
    expect(db.isSaved(film), isFalse);
  });

  test('supplementary characters in titles round-trip unchanged', () {
    const title = 'Local 🎬 HD';
    db.beginCatalogue()
      ..stage(
        ChannelBatch([ChannelRecord(ChannelId(1), ChannelGroupId(1), title)]),
      )
      ..commit();
    expect(db.channels(ChannelPage(limit: 1)).single.channel.title, title);
  });

  test(
    'exclusive cursor and bounded group pages have a stable numeric order',
    () {
      publish([10, 3, 5, 2, 1, 4]);
      expect(ids(ChannelPage(limit: 2)), [1, 2]);
      expect(ids(ChannelPage(after: ChannelId(2), limit: 2)), [3, 4]);
      expect(
        ids(
          ChannelPage(group: ChannelGroupId(2), after: ChannelId(2), limit: 2),
        ),
        [4, 10],
      );
      expect(ids(ChannelPage(after: ChannelId(10), limit: 1)), isEmpty);
      expect(ids(ChannelPage(group: ChannelGroupId(9), limit: 1)), isEmpty);
      expect(
        () => db.channels(ChannelPage(limit: 2)).clear(),
        throwsUnsupportedError,
      );
    },
  );

  test(
    'cancel halfway, retry and publish with exactly one change per commit',
    () async {
      publish([1]);
      final partial = db.beginCatalogue()..stage(batch([2, 3]));
      expect(db.beginCatalogue, throwsA(DatabaseFailure.busy));
      expect(ids(), [1]);
      partial.rollback();
      partial.rollback();
      expect(partial.commit, throwsA(DatabaseFailure.finished));
      await Future<void>.delayed(Duration.zero);
      expect(events, [DatabaseChange.catalogue]);
      expect(ids(), [1]);
      final retry = db.beginCatalogue()
        ..stage(batch([2, 3]))
        ..stage(batch([4, 5]));
      expect(ids(), [1]);
      final next = db.changes.first;
      retry.commit();
      expect(await next, DatabaseChange.catalogue);
      expect(ids(), [2, 3, 4, 5]);
      expect(events, [DatabaseChange.catalogue, DatabaseChange.catalogue]);
      expect(retry.commit, throwsA(DatabaseFailure.finished));
    },
  );

  test('a duplicate in a later batch aborts the entire replacement', () async {
    publish([1]);
    final refresh = db.beginCatalogue()..stage(batch([3]));
    expect(
      () => refresh.stage(batch([4, 3])),
      throwsA(DatabaseFailure.invalid),
    );
    expect(refresh.commit, throwsA(DatabaseFailure.finished));
    expect(ids(), [1]);
    publish([7]);
    await Future<void>.delayed(Duration.zero);
    expect(events, [DatabaseChange.catalogue, DatabaseChange.catalogue]);
    expect(ids(), [7]);
  });

  test(
    'favourites survive absence and changes while staging, until reset',
    () async {
      publish([1]);
      final refresh = db.beginCatalogue()..stage(batch([2]));
      db.setFavourite(ChannelId(1), enabled: true);
      db.setFavourite(ChannelId(1), enabled: true);
      refresh.commit();
      publish([1]);
      expect(db.channels(ChannelPage(limit: 1)).single.favourite, isTrue);
      final late = db.beginCatalogue()..stage(batch([9]));
      db.reset();
      expect(late.commit, throwsA(DatabaseFailure.finished));
      expect(ids(), isEmpty);
      db.reset();
      publish([1]);
      expect(db.channels(ChannelPage(limit: 1)).single.favourite, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(events, [
        DatabaseChange.catalogue,
        DatabaseChange.favourites,
        DatabaseChange.catalogue,
        DatabaseChange.catalogue,
        DatabaseChange.reset,
        DatabaseChange.reset,
        DatabaseChange.catalogue,
      ]);
    },
  );

  test(
    'close cancels staging, closes observers and rejects further work',
    () async {
      final done = db.changes.drain<void>();
      final tx = db.beginCatalogue()..stage(batch([3]));
      db.close();
      db.close();
      await done;
      expect(events, isEmpty);
      expect(tx.commit, throwsA(DatabaseFailure.finished));
      expect(db.beginCatalogue, throwsA(DatabaseFailure.closed));
      expect(db.reset, throwsA(DatabaseFailure.closed));
      expect(() => ids(), throwsA(DatabaseFailure.closed));
      expect(
        () => db.setFavourite(ChannelId(1), enabled: true),
        throwsA(DatabaseFailure.closed),
      );
    },
  );
}
