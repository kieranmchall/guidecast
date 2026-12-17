import 'package:catalogue_application/catalogue_application.dart';
import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:catalogue_presentation/catalogue_presentation.dart';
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
import 'package:library_application/library_application.dart';
import 'package:library_data/library_data.dart';
import 'package:library_domain/library_domain.dart';
import 'package:library_presentation/library_presentation.dart';
import 'package:navigation_presentation/navigation_presentation.dart';
import 'package:playback_application/playback_application.dart';
import 'package:playback_presentation/playback_presentation.dart';

import 'package:protection_application/protection_application.dart';
import 'package:protection_data/protection_data.dart';
import 'package:protection_domain/protection_domain.dart';
import 'package:protection_presentation/protection_presentation.dart';

import 'guidecast.dart';
import 'video.dart';

class SignedInLibrary extends StatefulWidget {
  const SignedInLibrary({
    super.key,
    required this.openSession,
    this.now = DateTime.now,
    this.onReset,
    this.surface,
    this.continuous = false,
  });
  final DateTime Function() now;
  final void Function()? onReset;
  final bool continuous;
  final GcVideoSurface? surface;
  final GuidecastSession Function() openSession;
  @override
  State<SignedInLibrary> createState() => _LibraryState();
}

class _LibraryState extends State<SignedInLibrary> with WidgetsBindingObserver {
  GuidecastSession? _session;
  CatalogueBloc? _bloc;
  late GcVideoSurface _surface;
  late Map<Shelf, OrganiseGroups> _groups;
  GuideBloc? _guide;
  ExtraGuideBloc? _extra;
  ProtectionBloc? _protection;
  bool _resetting = false, _failed = false, _lockedOut = false;
  Future<void>? _resetJob;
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
      _protection = ProtectionBloc(
        ManageProtection(
          SecureProtection(session.database, session.vault),
          stop: session.playback.stop,
          now: widget.now,
        ),
      );
      _surface = widget.surface ?? GuidecastVideo(session).surface;
      _groups = {
        for (final shelf in Shelf.values)
          shelf: OrganiseGroups(
            StoredGroups(session.database, switch (shelf) {
              Shelf.live => GroupFamily.live,
              Shelf.movies => GroupFamily.movies,
              Shelf.series => GroupFamily.series,
            }),
          ),
      };
      final repository = XtreamCatalogue(
        session.database,
        session.network,
        session.vault,
        now: widget.now,
      );
      final catalogue = _bloc = CatalogueBloc(
        RefreshCatalogue(ImportCatalogue(repository), now: widget.now),
      );
      _guide = GuideBloc(
        RefreshGuide(
          ProviderGuide(
            session.database,
            session.network,
            session.vault,
            now: widget.now,
          ),
          now: widget.now,
        ),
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
    } catch (_) {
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

  void _relock() {
    if (!mounted || _resetting) return;
    setState(() {
      try {
        _protection?.policy.relock();
        _lockedOut = false;
      } catch (_) {
        _lockedOut = true;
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
    final session = _session!;
    try {
      // Invalidate all producers before the first await. Any interrupted
      // wipe is resumed before publishing a catalogue on the next launch.
      _shutdown();
      session.database.markResetPending();
      await _draining;
      session.database.reset(keepPending: true);
      await session.vault.clear();
      session.database.reset();
      if (mounted) widget.onReset?.call();
    } catch (_) {
      if (mounted)
        setState(() {
          _failed = true;
        });
    }
  }

  void _shutdown() {
    if (_draining != null) return;
    final pin = _protection;
    try {
      pin?.policy.close();
    } catch (_) {
      _session?.player.stop();
    }
    // Closing invalidates each producer synchronously. View subscriptions
    // may remain attached until the reset frame unmounts the library.
    pin?.close();
    _extra?.close();
    _guide?.close();
    _bloc?.close();
    _draining = Future.wait<void>([
      if (_extra?.pending case final pending?) pending,
      if (pin?.policy.pending case final pending?) pending.then<void>((_) {}),
    ]).then((_) {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_resetting || _session == null) return;
    if (state == AppLifecycleState.resumed) {
      if (_protection!.policy.resume())
        _relock();
      else
        setState(() {});
      _bloc?.add(ResumeLibrary());
      _guide?.add(CheckGuide());
    } else {
      if (state == AppLifecycleState.hidden ||
          state == AppLifecycleState.paused ||
          state == AppLifecycleState.detached) {
        _session!.playback.stop();
        _protection!.dismissInput();
        _protection!.policy.background(_relock);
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
        _protection?.policy.pending == null) {
      session?.close();
    } else {
      pending?.whenComplete(() => session?.close());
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
              const GcStatus(
                kind: GcStatusKind.error,
                message: 'Reset incomplete. Check local and secure storage. Your library is locked.',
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
    if (_lockedOut)
      return GcPage(
        title: 'Library locked',
        body: GcButton(
          label: 'Retry locking groups',
          autofocus: true,
          onPressed: _relock,
        ),
      );
    final bloc = _bloc;
    if (bloc == null) {
      return GcPage(
        title: 'Open your library',
        body: GcForm(
          children: [
            const GcStatus(
              kind: GcStatusKind.error,
              message:
                  'Cannot open the library. Check access to local storage.',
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
    final protection = _protection!;
    GroupId key(Shelf shelf, String id) =>
        (family: Family.values.byName(shelf.name), id: id);
    bool allowed(Listing item) => protection.policy.mayOpen(
      key(item.id.shelf, item.id.providerId),
      item.groups.map((id) => key(item.id.shelf, id)),
    );
    Widget groups(Shelf shelf, FocusNode back, Widget child) => LibraryGroups(
      key: ValueKey(shelf),
      groups: _groups[shelf]!,
      sidebarTitle: widget.continuous
          ? switch (shelf) {
              Shelf.live => 'Live TV',
              Shelf.movies => 'Movies',
              Shelf.series => 'Series',
            }
          : null,
      locked: (id) => protection.policy.access(key(shelf, id)) == Access.locked,
      unlock: (id) => protection.ask(Action.unlock, key(shelf, id)),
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
      back: back,
      select: (id) => bloc.add(SelectGroup(shelf, id)),
      child: child,
    );
    Widget Function(FocusNode) section(Shelf shelf) =>
        (back) => groups(
          shelf,
          back,
          CatalogueList(
            bloc: bloc,
            shelf: shelf,
            back: back,
            allowed: allowed,
            continuous: widget.continuous,
          ),
        );
    return ProtectionGate(
      bloc: protection,
      reset: _reset,
      builder: (challenge) => GuidecastNavigation(
        challenge: challenge,
        continuous: widget.continuous,
        protection: ProtectionSettings(
          bloc: protection,
          reset: _reset,
          relock: _relock,
        ),
        status: LibraryProgress(bloc: bloc),
        extraGuide: ExtraGuideSettings(bloc: _extra!),
        leavePlayback: () {
          final session = _session!.playback;
          if (session.status == LiveStatus.idle) return false;
          session.stop();
          return true;
        },
        account: const GcPanel(
          title: 'Provider account',
          child: GcStatus(
            message: 'One Xtream login is saved on this device. If your login was rejected, check your subscription and connection limit with your provider.',
          ),
        ),
        live: (back, home, settings) => LiveBrowser(
          home: home,
          session: _session!.playback,
          surface: _surface,
          back: back,
          openSettings: settings,
          browser: !widget.continuous
              ? null
              : (play, preview, playingId) => groups(
                  Shelf.live,
                  back,
                  GuideListings(
                    bloc: _guide!,
                    builder: (_, footer) => CatalogueList(
                      bloc: bloc,
                      shelf: Shelf.live,
                      allowed: allowed,
                      back: back,
                      continuous: true,
                      onPlay: play,
                      preview: preview,
                      playingId: playingId,
                      schedule: _guide!.schedule,
                      footer: footer,
                    ),
                  ),
                ),
          channels: (play) => groups(
            Shelf.live,
            back,
            GuideListings(
              bloc: _guide!,
              builder: (details, footer) => CatalogueList(
                bloc: bloc,
                shelf: Shelf.live,
                allowed: allowed,
                back: back,
                onPlay: play,
                details: details,
                footer: footer,
              ),
            ),
          ),
        ),
        movies: section(Shelf.movies),
        series: section(Shelf.series),
      ),
    );
  }
}
