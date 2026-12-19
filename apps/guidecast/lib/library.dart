import 'package:account_application/account_application.dart';
import 'package:account_application/subtitles.dart';
import 'package:account_data/subtitles.dart';
import 'package:account_domain/account_domain.dart';
import 'package:account_presentation/account_presentation.dart';
import 'package:catalogue_application/catalogue_application.dart';
import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:catalogue_presentation/catalogue_presentation.dart';
import 'package:database_core/database_core.dart'
    show DatabaseFailure, LibraryKind;
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show
        AppLifecycleState,
        WidgetsBinding,
        WidgetsBindingObserver,
        BuildContext,
        FocusNode,
        State,
        StatefulWidget,
        ValueKey,
        Widget;
import 'package:guide_application/guide_application.dart';
import 'package:guide_data/guide_data.dart';
import 'package:guide_presentation/guide_presentation.dart';
import 'package:library_application/home.dart';
import 'package:library_application/library_application.dart';
import 'package:library_data/library_data.dart';
import 'package:library_data/search.dart';
import 'package:library_domain/library_domain.dart';
import 'package:library_domain/search.dart';
import 'package:library_presentation/home.dart';
import 'package:library_presentation/library_presentation.dart';
import 'package:library_presentation/search.dart';
import 'package:navigation_presentation/navigation_presentation.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/playback_domain.dart';
import 'package:playback_presentation/playback_presentation.dart';
import 'package:protection_application/protection_application.dart';
import 'package:protection_data/protection_data.dart';
import 'package:protection_domain/protection_domain.dart';
import 'package:protection_presentation/protection_presentation.dart';
import 'package:vault_core/vault_core.dart' show VaultFailure;

import 'channel_directory.dart';
import 'guidecast.dart';
import 'home.dart';
import 'local_poster.dart';
import 'search.dart';
import 'video.dart';

ProgressCause _progressCause(HistoryCause cause) => switch (cause) {
  HistoryCause.invalid => ProgressCause.invalid,
  HistoryCause.busy => ProgressCause.busy,
  HistoryCause.closed => ProgressCause.closed,
  HistoryCause.finished => ProgressCause.finished,
  HistoryCause.storage => ProgressCause.storage,
  HistoryCause.migration => ProgressCause.migration,
  HistoryCause.inaccessible => ProgressCause.inaccessible,
  HistoryCause.unknown => ProgressCause.unknown,
};

EpisodeCheckpoint episodeCheckpoint(ViewingSession recorder) {
  final failure = recorder.checkpointFailure;
  if (failure != null)
    return EpisodeCheckpoint.failed(_progressCause(failure.cause));
  return recorder.completionRecorded
      ? const EpisodeCheckpoint.recorded()
      : const EpisodeCheckpoint.stale();
}

final class _AccountPinFailure implements EditError {
  const _AccountPinFailure(this.failure);
  final PinFailure failure;
  @override
  String get code => failure.code;
  @override
  EditIssue get reason => switch (failure.cause) {
    PinCause.denied => EditIssue.readDenied,
    PinCause.inaccessible ||
    PinCause.closed ||
    PinCause.failed => EditIssue.readFailed,
    PinCause.missing ||
    PinCause.invalid ||
    PinCause.cleanup => EditIssue.pinRecord,
    PinCause.busy => EditIssue.pinBusy,
    PinCause.storage ||
    PinCause.migration ||
    PinCause.invalidDatabase ||
    PinCause.closedDatabase ||
    PinCause.finished => EditIssue.pinStorage,
    PinCause.unknown => EditIssue.pinUnavailable,
  };
}

enum _ResetStep {
  retire('AC40'),
  mark('AC41'),
  drain('AC42'),
  erase('AC43'),
  vault('AC44'),
  finish('AC45');

  const _ResetStep(this.prefix);
  final String prefix;
  String code(Object error) {
    final cause = switch (error) {
      DatabaseFailure.invalid || VaultFailure.invalid => '1',
      DatabaseFailure.busy => '2',
      DatabaseFailure.closed || VaultFailure.closed => '3',
      DatabaseFailure.finished || VaultFailure.missing => '4',
      DatabaseFailure.storage || VaultFailure.failed => '5',
      DatabaseFailure.migration || VaultFailure.cleanupRequired => '6',
      VaultFailure.denied => '7',
      VaultFailure.inaccessible => '8',
      _ => '9',
    };
    return '$prefix$cause';
  }
}

class SignedInLibrary extends StatefulWidget {
  const SignedInLibrary({
    super.key,
    required this.openSession,
    this.now = DateTime.now,
    this.deviceLanguage = GcApp.deviceLanguage,
    this.onReset,
    this.onReplaced,
    this.editor,
    this.onTune,
    this.livePreview,
    this.keepPlayingWhenHidden = false,
    this.video,
  });
  final DateTime Function() now;
  final String? Function() deviceLanguage;

  /// macOS can report a fully covered window as hidden even during an app switch.
  final bool keepPlayingWhenHidden;
  final GcVideoSurface? video;

  /// Supplied only while an active live session owns the preview.
  final GcVideoSurface? livePreview;
  final void Function()? onReset, onReplaced;
  final EditAccount? editor;
  final void Function(String id, String label)? onTune;
  final GuidecastSession Function() openSession;
  @override
  State<SignedInLibrary> createState() => _LibraryState();
}

class _LibraryState extends State<SignedInLibrary> with WidgetsBindingObserver {
  GuidecastSession? _session;
  CatalogueBloc? _bloc;
  bool _firstDownload = false;
  String? _openFailure;
  WatchOnDemand? _watch;
  ViewingId? _recordedEpisode;
  ({Object token, EpisodeCheckpoint result})? _completedEpisode;
  GcVideoSurface? _video;
  late Map<Shelf, OrganiseGroups> _groups;
  late ManageFavourites _favourites;
  late ManageHistory _history;
  late StoredSearch _search;
  late XtreamCatalogue _catalogue;
  late ObserveHome _home;
  late ProviderGuide _providerGuide;
  GuideBloc? _guide;
  WatchGuideWindow? _window;
  late GuideChannels _channels;
  String? _liveGroup, _favouriteAnchor;
  late FindChannelGroup _channelGroups;
  final _groupNavigation = GroupNavigation();
  final _groupPicker = ChannelGroupPicker();
  final _liveHandoff = LiveBrowserHandoff();

  Future<bool> _showChannelGroup(
    BuildContext context,
    String channel,
    bool Function() current, {
    bool returning = false,
    void Function()? openLive,
  }) {
    final source = _liveGroup;
    final session = _session;
    final owner = session?.playback.states.listen((_) {
      if (!current()) _groupPicker.invalidate();
    });
    return _groupPicker
        .open(
          context,
          _channelGroups,
          channel,
          returnGroup: returning ? StoredFavourites.group : null,
          current: () =>
              mounted &&
              identical(session, _session) &&
              _liveGroup == source &&
              current(),
          reveal: (group, index) {
            if (openLive != null) {
              final playback = session?.playback;
              final title = playback?.channelLabel;
              if (playback == null ||
                  title == null ||
                  _channels.accessible(channel)?.label != title)
                return false;
              try {
                if (_groups[Shelf.live]!.selectExact(group) == null)
                  return false;
              } on GroupFailure catch (failure) {
                throw failure.sidebar;
              }
              _favouriteAnchor = null;
              _liveGroup = group;
              _window!.selectGroup(group);
              _navigation.openChannel(
                channel,
                title,
                index,
                widget.now(),
                previewOnly: true,
              );
              openLive();
              final generation = playback.generation;
              GcFrame.afterLayout(() {
                // A challenge can replace the destination before it mounts.
                if (!_navigation.mounted && playback.generation == generation)
                  playback.stop();
              });
              return true;
            }
            if (!_navigation.mounted || !_groupNavigation.reveal(group))
              return false;
            if (source == StoredFavourites.group) {
              _favouriteAnchor = _window?.selectedChannel ?? channel;
            }
            if (returning) _favouriteAnchor = null;
            _liveGroup = group;
            return _navigation.reveal(group, channel, index, widget.now());
          },
        )
        .whenComplete(() => owner?.cancel());
  }

  ({GroupId item, ViewingSession recorder})? _viewing;

  GroupId? get _playing {
    final live = _session?.playback.channelId;
    if (live == null) return _viewing?.item;
    // Fail closed on ambiguous ownership of the shared player.
    return _viewing == null ? (family: Family.live, id: live) : null;
  }

  bool _allowed(
    GroupId item,
    Iterable<GroupId> groups, {
    bool readOnly = false,
  }) {
    final policy = _protection?.policy;
    if (!mounted || _resetting || _lockedOut || policy == null) return false;
    // A window can become visible before it becomes active. Keep the
    // whole authorized guide visible, but gate new tunes separately.
    if (widget.keepPlayingWhenHidden && (readOnly || item == _playing)) {
      return policy.mayContinue(item, groups);
    }
    return policy.mayOpen(item, groups);
  }

  bool _available(String id) =>
      _allowed((family: Family.live, id: id), const []);

  CorrectSchedule? _corrections;
  final _navigation = ScheduleNavigation();
  final _homeChannels = HomeChannelMemory();
  ExtraGuideBloc? _extra;
  ProtectionBloc? _protection;
  ManageSubtitleAccount? _subtitles;
  bool _resetting = false, _failed = false;
  PinFailure? _lockFailure;
  bool get _lockedOut => _lockFailure != null;
  Future<void>? _resetJob;
  String? _interrupted;
  Future<void>? _draining;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _open();
  }

  void _open() {
    try {
      final session = _session = widget.openSession();
      if (session.database.resetPending) {
        _resetting = true;
        _resetJob = _erase();
        return;
      }
      _firstDownload = LibraryKind.values.every(
        (kind) => session.database.count(kind) == null,
      );
      _search = StoredSearch(session.database);
      _history = ManageHistory(StoredHistory(session.database), widget.now);
      final onDemand = XtreamOnDemandSession(
        session.player,
        session.database,
        session.vault,
        session.origins,
        resolveSubtitle: session.resolveSubtitle,
        beginHistory: (item) {
          _completedEpisode = null;
          late final ViewingSession recorder;
          try {
            recorder = _history.begin((
              listing: item.providerId,
              episode: item.episode?.id,
            ), restart: item.restart);
          } on HistoryFailure catch (failure) {
            throw ResumeFailure(switch (failure.operation) {
              HistoryOperation.read => ResumeStep.read,
              HistoryOperation.restart => ResumeStep.restart,
              _ => ResumeStep.open,
            }, _progressCause(failure.cause));
          }
          _viewing = (
            item: (
              family: item.episode == null ? Family.movies : Family.series,
              id: item.providerId,
            ),
            recorder: recorder,
          );
          return (
            resume: recorder.resume,
            tracks: recorder.tracks,
            rememberTracks: recorder.rememberTracks,
            observe: recorder.observe,
            flush: recorder.flush,
            finish: (ended) {
              final current = identical(_viewing?.recorder, recorder);
              if (current) _viewing = null;
              recorder.finish(ended);
              if (current &&
                  recorder.playbackRecorded &&
                  item.episode != null) {
                _recordedEpisode = (
                  listing: item.providerId,
                  episode: item.episode?.id,
                );
              }
              if (ended && item.episode != null) {
                _completedEpisode = (
                  token: item.selectionToken,
                  result: episodeCheckpoint(recorder),
                );
              }
            },
          );
        },
      );
      final directory = session.openSubtitleDirectory(onDemand, widget.now);
      _subtitles = ManageSubtitleAccount(
        StoredSubtitleAccount(
          session.vault,
          widget.now,
          authenticator: session.subtitleAuthenticator,
          commit: widget.editor?.bindSubtitleChanges?.call(),
        ),
        widget.now,
        onCommit: session.subtitleAccountChanging,
      );
      _watch = WatchOnDemand(
        onDemand,
        subtitles: directory,
        downloadSubtitle: directory?.downloadSubtitle,
        deviceLanguage: widget.deviceLanguage,
      );
      _video = widget.video ?? GuidecastVideo(session).surface;
      _protection = ProtectionBloc(
        ManageProtection(
          SecureProtection(session.database, session.vault),
          stop: () {
            try {
              session.revokeSubtitleAccess(deferCleanupFailure: true);
            } finally {
              session.playback.stop();
              session.player.stop();
            }
          },
          now: widget.now,
        ),
      );
      bool allowed(FavouriteId item) =>
          mounted &&
          !_resetting &&
          !_lockedOut &&
          _protection!.policy.mayOpen((
            family: Family.values.byName(item.family.name),
            id: item.id,
          ), const []);
      _favourites = ManageFavourites(
        StoredFavourites(session.database),
        allowed,
      );
      _channelGroups = FindChannelGroup(
        StoredChannelGroups(session.database),
        (channel) => allowed((family: GroupFamily.live, id: channel)),
      );
      _home = homeFeed(session.database, allowed);
      _groups = {
        for (final shelf in Shelf.values)
          shelf: OrganiseGroups(
            StoredGroups(session.database, switch (shelf) {
              Shelf.live => GroupFamily.live,
              Shelf.movies => GroupFamily.movies,
              Shelf.series => GroupFamily.series,
            }),
            favouritesGroup: StoredFavourites.group,
          ),
      };
      final titles = XtreamTitles(
        session.database,
        session.network,
        session.vault,
        session.origins,
        checkPoster: posterSizeFailure,
      );
      _catalogue = XtreamCatalogue(
        session.database,
        session.network,
        session.vault,
        titles: titles,
        detailedImportErrors: true,
        now: widget.now,
      );
      final catalogue = _bloc = CatalogueBloc(
        RefreshCatalogue(ImportCatalogue(_catalogue), now: widget.now),
        titles: BrowseTitles(titles),
      );
      final guide = _providerGuide = ProviderGuide(
        session.database,
        session.network,
        session.vault,
        now: widget.now,
      );
      _corrections = CorrectSchedule(
        guide,
        () => _guide?.add(RecalculateListings()),
      );
      _window = WatchGuideWindow(
        LocalSchedule(
          session.database,
          guide,
          session.network,
          session.vault,
          session.origins,
        ),
        now: widget.now,
      );
      final schedule = RefreshGuide(guide, now: widget.now);
      _liveGroup = null;
      _favouriteAnchor = null;
      _channels = GuideChannels(
        session.database,
        schedule,
        () => _liveGroup,
        _available,
      );
      _guide = GuideBloc(
        schedule,
        catalogue.stream
            .map((state) => state[Shelf.live]?.page)
            .distinct()
            .map(
              (page) => [
                if (page != null)
                  for (final item in page.items) item.id.providerId,
              ],
            ),
      );
      _extra = ExtraGuideBloc(
        ManageExtraGuide(
          ExtraGuide(
            session.database,
            session.network,
            session.vault,
            now: widget.now,
          ),
        ),
        () => _guide?.add(RecalculateListings()),
      );
      catalogue.add(OpenLibrary());
    } catch (error) {
      _openFailure = libraryOpenIssue(error).code;
      _shutdown();
      _bloc = null;
      _protection = null;
      _guide = null;
      _extra = null;
      _draining = null;
      _session?.close();
      _session = null;
    }
  }

  void _expire() =>
      _relock(playing: widget.keepPlayingWhenHidden ? _playing : null);

  void _relock({GroupId? playing}) {
    if (!mounted || _resetting) return;
    _groupPicker.invalidate();
    _viewing?.recorder.flush();
    setState(() {
      var retained = false;
      try {
        retained = _protection!.policy.relock(playing: playing);
        // The stop callback revokes subtitles on every other relock.
        // Permission to keep the current video never extends to downloads.
        if (retained) _session!.revokeSubtitleAccess(deferCleanupFailure: true);
        _lockFailure = null;
      } on PinFailure catch (failure) {
        _lockFailure = failure;
      } catch (_) {
        _lockFailure = const PinFailure(PinStep.relock, PinCause.unknown);
      }
      if (!retained) {
        _watch?.stop();
        _bloc?.concealDetails();
      }
    });
  }

  void _reset() {
    if (_resetting && !_failed) return;
    setState(() {
      _resetting = true;
      _failed = false;
    });
    _resetJob = _erase();
  }

  Future<void> _erase() async {
    try {
      await _clear();
      if (mounted) widget.onReset?.call();
    } catch (_) {
      if (mounted)
        setState(() {
          _failed = true;
        });
    }
  }

  Future<void> _clear() async {
    final session = _session!;
    // Stop old producers synchronously. Keep the reset marker until the
    // private stores are empty, including after a crash or failed wipe.
    var step = _ResetStep.retire;
    try {
      _shutdown();
      GcArtwork.evictAll();
      step = _ResetStep.mark;
      session.database.markResetPending();
      step = _ResetStep.drain;
      await _draining;
      step = _ResetStep.erase;
      session.database.reset(keepPending: true);
      session.clearSubtitleArchive();
      step = _ResetStep.vault;
      await session.vault.clear();
      step = _ResetStep.finish;
      session.database.reset();
    } catch (error) {
      _interrupted = step.code(error);
      throw EditIssue.cleanup;
    }
  }

  Widget? _account(ProtectionBloc protection) {
    final editor = widget.editor;
    if (editor == null) return null;
    final policy = protection.policy;
    bool Function() guard() {
      final active = policy.accountGuard();
      return () => mounted && !_resetting && !_lockedOut && active();
    }

    Future<EditError?> authorize(String pin) async {
      try {
        return switch (await policy.authorizeAccount(pin)) {
          Decision.accepted => null,
          Decision.invalid => EditIssue.pinRequired,
          Decision.incorrect || Decision.mismatch => EditIssue.wrongPin,
          Decision.throttled => EditIssue.throttled,
          Decision.cancelled => EditIssue.cancelled,
          Decision.unavailable => EditIssue.pinUnavailable,
        };
      } on PinFailure catch (failure) {
        return _AccountPinFailure(failure);
      }
    }

    return GcForm(
      children: [
        AccountSettings(
          editor: editor,
          guard: guard,
          authorize: authorize,
          clear: () {
            setState(() => _resetting = true);
            return _resetJob = _clear();
          },
          complete: (result) {
            if (!mounted) return;
            if (result == AccountChange.replaced) {
              widget.onReplaced?.call();
            } else {
              widget.onReset?.call();
            }
          },
          interrupted: (issue) {
            if (!mounted) return;
            setState(() {
              _interrupted ??= issue.code;
              _failed = true;
            });
          },
        ),
        SubtitleSettings(
          account: _subtitles!,
          guard: guard,
          authorize: authorize,
        ),
      ],
    );
  }

  void _shutdown() {
    if (_draining != null) return;
    final pin = _protection;
    _groupPicker.invalidate(disposing: true);
    // Detach before policy disposal invokes the relock callback. Closing a
    // library alone preserves approved restart files.
    _session?.retirePreparedSubtitles();
    try {
      pin?.policy.close();
    } catch (_) {
      _session?.player.stop();
    }
    // Closing invalidates each producer synchronously. View subscriptions
    // may remain attached until the reset frame unmounts the library.
    pin?.close();
    _subtitles?.close();
    _window?.dispose();
    _extra?.close();
    _guide?.close();
    _session?.playback.stop();
    _watch?.stop();
    _bloc?.close();
    _draining = Future.wait<void>([
      if (_extra?.pending case final pending?) pending,
      if (_subtitles?.pending case final pending?) pending,
      if (pin?.policy.pending case final pending?) pending.then<void>((_) {}),
    ]).then((_) {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_resetting || _session == null) return;
    if (state == AppLifecycleState.resumed) {
      if (_protection!.policy.resume())
        _expire();
      else
        setState(() {});
      _bloc?.add(ResumeLibrary());
      _guide?.add(CheckGuide());
    } else {
      if (state == AppLifecycleState.hidden ||
          state == AppLifecycleState.paused ||
          state == AppLifecycleState.detached) {
        _groupPicker.invalidate();
        if (widget.keepPlayingWhenHidden && state == AppLifecycleState.hidden) {
          _viewing?.recorder.flush();
        } else {
          _session?.playback.stop();
          _watch?.stop();
        }
        _protection!.dismissInput();
        _protection!.policy.background(_expire);
      } else if (widget.keepPlayingWhenHidden &&
          _protection!.policy.checkExpiry()) {
        _expire();
      }
      _guide?.add(PauseGuide());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _shutdown();
    // A native vault write may complete after cancellation. Keep both
    // stores open until the repository finishes or restores the old URL.
    final session = _session;
    final pending = _resetJob ?? _draining;
    if (_resetJob == null &&
        _extra?.pending == null &&
        _subtitles?.pending == null &&
        _protection?.policy.pending == null) {
      session?.close();
    } else {
      pending?.then<void>(
        (_) => session?.close(),
        onError: (Object _) => session?.close(),
      );
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_resetting)
      return GcPage(
        title: 'Reset Guidecast',
        body: GcForm(
          children: [
            if (_failed) ...[
              GcStatus(
                kind: GcStatusKind.error,
                message: _interrupted == null
                    ? 'Reset incomplete. Check local and secure storage. Your library is locked.'
                    : 'Reset interrupted. Check local and secure storage. Retry reset, then sign in again. ($_interrupted)',
              ),
              GcButton(
                label: 'Retry reset',
                autofocus: true,
                onPressed: _reset,
              ),
            ] else
              const GcStatus(
                kind: GcStatusKind.loading,
                message: 'Clearing local data…',
              ),
          ],
        ),
      );
    if (_lockFailure case final failure?) {
      final recovery = switch (failure.cause) {
        PinCause.busy => 'Local storage is busy. Wait a moment and retry.',
        PinCause.storage =>
          'Check free space and access to local storage, then retry.',
        PinCause.closedDatabase ||
        PinCause.migration ||
        PinCause.finished => 'Reopen Guidecast and try again.',
        _ =>
          'Retry locking groups. If the problem continues, reopen Guidecast.',
      };
      return GcPage(
        title: 'Library locked',
        body: GcForm(
          children: [
            GcStatus(
              kind: GcStatusKind.error,
              message: 'Couldn’t lock all groups. $recovery (${failure.code})',
            ),
            GcButton(
              label: 'Retry locking groups',
              autofocus: true,
              onPressed: _relock,
            ),
          ],
        ),
      );
    }
    final bloc = _bloc;
    if (bloc == null) {
      return GcPage(
        title: 'Open your library',
        body: GcForm(
          children: [
            GcStatus(
              kind: GcStatusKind.error,
              message:
                  'Signed in on this device. Cannot open the library. Check local storage and retry. ($_openFailure)',
            ),
            GcButton(
              label: 'Try again',
              autofocus: true,
              onPressed: () => setState(_open),
            ),
          ],
        ),
      );
    }
    if (_firstDownload) {
      return FirstLibraryDownload(
        bloc: bloc,
        openHome: () => setState(() => _firstDownload = false),
      );
    }
    final protection = _protection!;
    GroupId key(Shelf shelf, String id) =>
        (family: Family.values.byName(shelf.name), id: id);
    bool allowed(Listing item) => _allowed(
      key(item.id.shelf, item.id.providerId),
      item.groups.map((id) => key(item.id.shelf, id)),
    );
    String title(Shelf shelf) => switch (shelf) {
      Shelf.live => 'Live TV',
      Shelf.movies => 'Movies',
      Shelf.series => 'Series',
    };
    bool locked(Shelf shelf, String id) =>
        protection.policy.access(key(shelf, id)) == Access.locked;
    void select(Shelf shelf, String? id) {
      if (shelf == Shelf.live) {
        final changed = _liveGroup != id;
        _liveGroup = id;
        _window?.selectGroup(id);
        if (changed &&
            id == StoredFavourites.group &&
            _favouriteAnchor != null) {
          final anchor = _favouriteAnchor!;
          _favouriteAnchor = null;
          try {
            final index = _channelGroups.position(anchor, id!);
            if (index != null)
              _window?.startAt(anchor, widget.now(), index: index);
          } on ChannelGroupFailure {
            // The ordinary Favourites selection still works without a shortcut.
          }
        }
      }
      bloc.add(SelectGroup(shelf, id));
    }

    Widget groups(Shelf shelf, FocusNode back, Widget child) => LibraryGroups(
      key: ValueKey(shelf),
      navigation: shelf == Shelf.live ? _groupNavigation : null,
      groups: _groups[shelf]!,
      sidebarTitle: title(shelf),
      locked: (id) => locked(shelf, id),
      unlock: (id) => protection.ask(Action.unlock, key(shelf, id)),
      back: back,
      select: (id) => select(shelf, id),
      child: child,
    );
    Widget groupEditor(GroupLibrary library, void Function() done) {
      final shelf = switch (library) {
        GroupLibrary.live => Shelf.live,
        GroupLibrary.movies => Shelf.movies,
        GroupLibrary.series => Shelf.series,
      };
      return LibraryGroups.editor(
        key: ValueKey(library),
        groups: _groups[shelf]!,
        sidebarTitle: title(shelf),
        locked: (id) => locked(shelf, id),
        select: (id) => select(shelf, id),
        done: done,
        protection: (id) {
          final target = key(shelf, id);
          final locked = protection.policy.access(target) != Access.unprotected;
          return GcButton(
            label: locked ? 'Remove protection' : 'Protect group',
            kind: GcButtonKind.secondary,
            onPressed: () =>
                protection.ask(locked ? Action.remove : Action.protect, target),
          );
        },
      );
    }

    final selection = SelectProgramme(_session!.playback, _available);
    OnDemandTarget target(Listing item, {TitleDetails? details}) =>
        OnDemandTarget(
          item.id.providerId,
          item.title,
          format: item.format,
          movieYear:
              movieReleaseYear(details?.year) ?? movieReleaseYear(item.year),
        );
    OnDemandTarget episodeTarget(Listing show, Episode episode) =>
        OnDemandTarget(
          show.id.providerId,
          show.title,
          format: episode.format,
          episode: (
            id: episode.id.providerId,
            title: episode.title,
            season: episode.season,
            number: episode.number,
          ),
        );
    FavouriteId favouriteId(Shelf shelf, String id) =>
        (family: GroupFamily.values.byName(shelf.name), id: id);
    Widget favourite(
      Shelf shelf,
      FocusNode back,
      String id,
      String title, {
      bool compact = false,
      void Function()? afterRemoval,
    }) => FavouriteAction(
      library: _favourites,
      item: favouriteId(shelf, id),
      title: title,
      compact: compact,
      onRemoved: () {
        if (bloc.selectedGroup(shelf) != StoredFavourites.group) return;
        if (afterRemoval != null) {
          afterRemoval();
        } else {
          GcFocus.afterLayout(back);
        }
      },
    );
    // The overlay keeps focus even when removing the current row from
    // the guide's Favourites group. Never send focus behind the player.
    Widget playbackFavourite(String id, String title) => FavouriteAction(
      library: _favourites,
      item: favouriteId(Shelf.live, id),
      title: title,
      onRemoved: () {},
    );
    CatalogueList catalogue(Shelf shelf, FocusNode back) => CatalogueList(
      bloc: bloc,
      shelf: shelf,
      back: back,
      allowed: allowed,
      // The catalogue observes the same commits as the favourites store.
      // Read only the visible posters when their listing page is rebuilt.
      isFavourite: (id) {
        try {
          return _favourites.saved(favouriteId(shelf, id));
        } on FavouriteFailure {
          return null;
        }
      },
      favourite: (id, title, {required afterRemoval}) =>
          favourite(shelf, back, id, title, afterRemoval: afterRemoval),
      viewingActions: (item, episode, focus, allowed, play) => ViewingActions(
        history: _history,
        id: (listing: item.id.providerId, episode: episode?.id.providerId),
        focus: focus,
        allowed: allowed,
        play: play,
      ),
      canPlayEpisode: (show, episode) =>
          show.id.shelf == Shelf.series &&
          episode.id.series == show.id &&
          episodeTarget(show, episode).supported,
      playEpisode:
          (
            context,
            show,
            episode,
            allowed,
            restart,
            following,
            advanced,
          ) async {
            _recordedEpisode = null;
            await showOnDemand(
              context,
              _watch!,
              episodeTarget(show, episode),
              _video!,
              allowed,
              restart: restart,
              episodes: (
                recorded: (finished) {
                  final saved = _completedEpisode;
                  return saved != null && saved.token == finished.selectionToken
                      ? saved.result
                      : const EpisodeCheckpoint.stale();
                },
                following: (finished) {
                  final window = following(finished.streamId);
                  if (window == null || window.current.id.series != show.id)
                    return null;
                  final current = episodeTarget(show, window.current);
                  if (current.episode != finished.episode ||
                      current.format != finished.format)
                    return null;
                  final next = window.next;
                  if (next != null && next.id.series != show.id) return null;
                  return (
                    next: next == null ? null : episodeTarget(show, next),
                  );
                },
                advanced: advanced,
              ),
            );
            final saved = _recordedEpisode;
            _recordedEpisode = null;
            return saved?.listing == show.id.providerId ? saved?.episode : null;
          },
      canPlay: (item) =>
          item.id.shelf == Shelf.movies && target(item).supported,
      playMovie: (context, item, allowed, restart) => showOnDemand(
        context,
        _watch!,
        target(item, details: bloc.titles?.cached(item)),
        _video!,
        allowed,
        restart: restart,
      ),
    );
    Widget Function(FocusNode) section(Shelf shelf) =>
        (back) => groups(shelf, back, catalogue(shelf, back));
    bool current() => mounted && !_resetting && !_lockedOut;
    GcPosterLoader loadPoster(SearchHit hit) {
      bool active() => current() && identical(bloc, _bloc);
      final shelf = switch (hit.kind) {
        SearchKind.movie => Shelf.movies,
        SearchKind.series => Shelf.series,
        _ => null,
      };
      final item = shelf == null || !active()
          ? null
          : _catalogue.resolvePoster((
              shelf: shelf,
              providerId: hit.id,
            ), hit.title);
      if (item == null || !allowed(item))
        return LocalPoster(null, (_) async => null);
      return LocalPoster(item.subtitle, (released) async {
        if (!active() || !allowed(item)) return null;
        final bytes = await bloc.titles?.poster(item, released: released);
        return active() && allowed(item) ? bytes : null;
      });
    }

    Future<void> openLocal(
      BuildContext context,
      SearchHit hit,
      FocusNode field, {
      bool fromHome = false,
      void Function()? openLive,
      String? resumeEpisode,
    }) => openLocalResult(
      context,
      hit,
      source: _search,
      fromHome: fromHome,
      resumeEpisode: resumeEpisode,
      current: current,
      session: _session!,
      guide: _providerGuide,
      surface: _video!,
      now: widget.now,
      catalogue: (shelf) => catalogue(shelf, field),
      playbackFavourite: playbackFavourite,
      selection: selection,
      available: _available,
      handoff: _liveHandoff,
      guideAccess: (id, label) =>
          current() && _channels.accessible(id)?.label == label,
      showGroup: openLive == null
          ? null
          : (overlay, id, playing) =>
                _showChannelGroup(overlay, id, playing, openLive: openLive),
      onTune: widget.onTune,
      preview: widget.livePreview,
    );
    return ProtectionGate(
      bloc: protection,
      reset: _reset,
      builder: (challenge) => GuidecastNavigation(
        challenge: challenge,
        groupEditor: groupEditor,
        libraryProgress: LibraryProgress(bloc: bloc),
        account: _account(protection),
        protection: ProtectionSettings(
          bloc: protection,
          reset: _reset,
          relock: _relock,
        ),
        extraGuide: ExtraGuideSettings(bloc: _extra!),
        leaveGuide: () {
          if (_navigation.back()) return true;
          final playback = _session!.playback;
          if (playback.status == LiveStatus.idle) return false;
          playback.stop();
          return true;
        },
        live: (back, settings) => LiveBrowser(
          session: _session!.playback,
          directory: _channels,
          handoff: _liveHandoff,
          showGroup: _showChannelGroup,
          favourite: playbackFavourite,
          now: widget.now,
          surface: _video!,
          openSettings: settings,
          channels: (play, preview) => groups(
            Shelf.live,
            back,
            GuideListings(
              bloc: _guide!,
              builder: (notice) => GcGuideViewport(
                status: CatalogueList(
                  bloc: bloc,
                  shelf: Shelf.live,
                  allowed: allowed,
                  back: back,
                  statusOnly: true,
                ),
                child: ScheduleBrowser(
                  preview: widget.livePreview ?? preview,
                  openPreview: widget.livePreview == null && preview != null
                      ? selection.preview(play)
                      : null,
                  navigation: _navigation,
                  channelGroup: (context, id, current) {
                    if (_liveGroup == StoredFavourites.group) {
                      return (
                        label: 'Show in channel group',
                        returning: false,
                        open: () => _showChannelGroup(context, id, current),
                      );
                    }
                    final anchor = _favouriteAnchor;
                    if (anchor == null) return null;
                    try {
                      if (_favourites.saved(favouriteId(Shelf.live, anchor)) !=
                          true) {
                        _favouriteAnchor = null;
                        return null;
                      }
                    } on FavouriteFailure {
                      return null;
                    }
                    return (
                      label: 'Return to Favourites',
                      returning: true,
                      open: () => _showChannelGroup(
                        context,
                        anchor,
                        current,
                        returning: true,
                      ),
                    );
                  },
                  window: _window!,
                  playFullScreen: (id, label) {
                    if (_liveGroup != StoredFavourites.group ||
                        _channels.inGroup(id)?.label != label)
                      return;
                    selection.activate(
                      id,
                      label,
                      widget.onTune ??
                          (id, label) => play(id, label, fullScreen: true),
                    );
                  },
                  corrections: _corrections,
                  favourite: (id, title, {required compact}) =>
                      favourite(Shelf.live, back, id, title, compact: compact),
                  onTune: (id, label) =>
                      selection.activate(id, label, widget.onTune ?? play),
                  allowed: (id) => _allowed(
                    (family: Family.live, id: id),
                    const [],
                    readOnly: true,
                  ),
                  notice: notice,
                ),
              ),
            ),
          ),
        ),
        search: (field, back, openLive) => LibrarySearch(
          source: _search,
          loadPoster: loadPoster,
          field: field,
          back: back,
          open: (context, hit) =>
              openLocal(context, hit, field, openLive: openLive),
        ),
        home: (fallback, openLive) => HomeShelves(
          channels: (
            memory: _homeChannels,
            open: (id, title, index) {
              if (!current() || !_available(id)) return;
              const group = StoredFavourites.group;
              _groups[Shelf.live]!.select(group);
              // Set the first guide window before the group pane publishes
              // the same selection to the catalogue.
              _liveGroup = group;
              _favouriteAnchor = null;
              _window!.selectGroup(group);
              _navigation.openChannel(id, title, index, widget.now());
              openLive();
            },
          ),
          feed: _home,
          poster: (card) => loadPoster(homeDestination(card)),
          fallback: fallback,
          open: (context, card) => openLocal(
            context,
            homeDestination(card),
            fallback,
            fromHome: true,
            resumeEpisode: card.episode,
          ),
        ),
        movies: section(Shelf.movies),
        series: section(Shelf.series),
      ),
    );
  }
}
