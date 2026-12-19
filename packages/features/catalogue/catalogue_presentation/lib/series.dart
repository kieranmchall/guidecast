part of 'catalogue_presentation.dart';

typedef _EpisodeLocation = ({Season season, Episode episode});

_EpisodeLocation? _locate(List<Season>? seasons, EpisodeId id) {
  for (final season in seasons ?? const <Season>[]) {
    for (final episode in season.episodes) {
      if (episode.id == id) return (season: season, episode: episode);
    }
  }
  return null;
}

Widget _episodeUnavailable(BuildContext context) => GcForm(
  children: [
    const GcStatus(message: 'This episode is no longer available.'),
    GcButton(
      label: 'Back to Home',
      autofocus: true,
      onPressed: () => GcTheatre.dismissDetails(context),
    ),
  ],
);

// Each visit owns its callbacks, even if the same episode is chosen again.
final class _Selection {
  const _Selection({
    this.season,
    this.episode,
    this.restore,
    this.direct = false,
  });
  final Season? season;
  final Episode? episode;
  final String? restore;
  final bool direct;
}

sealed class _Browse {}

final class _ChooseSeason extends _Browse {
  _ChooseSeason(this.season);
  final Season season;
}

final class _ChooseEpisode extends _Browse {
  _ChooseEpisode(this.episode);
  final Episode episode;
}

final class _Up extends _Browse {}

final class _ReturnToList extends _Browse {
  _ReturnToList(this.season, this.id);
  final Season season;
  final String id;
}

String _seasonLabel(Season season) => switch (season.number) {
  null => 'Other episodes',
  specialSeason => 'Specials',
  final n => 'Season $n',
};
String _episodeLabel(Episode e) =>
    e.number == null ? e.title : 'Episode ${e.number} · ${e.title}';

final class _SeriesBloc extends Bloc<_Browse, _Selection> {
  _SeriesBloc(_EpisodeLocation? shortcut)
    : super(
        _Selection(
          season: shortcut?.season,
          restore: shortcut?.episode.id.providerId,
          direct: shortcut != null,
        ),
      ) {
    on<_Browse>((event, emit) {
      switch (event) {
        case _ChooseSeason(:final season):
          if (state.season == null) emit(_Selection(season: season));
        case _ChooseEpisode(:final episode):
          if (state.season?.episodes.contains(episode) == true)
            emit(
              _Selection(
                season: state.season,
                episode: episode,
                direct: state.direct,
              ),
            );
        case _ReturnToList(:final season, :final id):
          emit(_Selection(season: season, restore: id, direct: state.direct));
        case _Up():
          final current = state;
          if (current.episode case final episode?) {
            emit(
              _Selection(
                season: current.season,
                restore: episode.id.providerId,
                direct: current.direct,
              ),
            );
          } else if (current.season case final season?) {
            emit(_Selection(restore: _seasonLabel(season)));
          }
      }
    });
  }
}

class _SeriesView extends StatefulWidget {
  const _SeriesView({
    super.key,
    required this.item,
    required this.shortcut,
    required this.favourite,
    required this.supports,
    required this.play,
    required this.viewingActions,
    required this.allowed,
    required this.info,
    required this.refresh,
  });
  final Listing item;
  final _EpisodeLocation? shortcut;
  final Widget? favourite;
  final bool Function(Episode) supports;
  final Future<String?> Function(Episode, bool, void Function(String)) play;
  final Widget Function(
    Listing,
    Episode?,
    FocusNode?,
    bool Function(),
    void Function(bool),
  )?
  viewingActions;
  final bool Function(Episode) allowed;
  final _Info info;
  final void Function() refresh;
  @override
  State<_SeriesView> createState() => _SeriesViewState();
}

class _SeriesViewState extends State<_SeriesView> {
  late final _bloc = _SeriesBloc(widget.shortcut);
  final _return = FocusNode();
  final _play = FocusNode();
  bool _playing = false;
  late String? _lastWatched = widget.shortcut?.episode.id.providerId;
  Future<void> _open(_Selection selection, [bool restart = false]) async {
    if (!mounted || _playing || _bloc.state != selection) return;
    final episode = selection.episode!;
    if (!widget.allowed(episode)) return;
    _playing = true;
    try {
      var latest = episode.id.providerId;
      final recorded = await widget.play(episode, restart, (id) => latest = id);
      if (!mounted || _bloc.state != selection) return;
      if (widget.shortcut != null && recorded != null) _lastWatched = recorded;
      final location = _locate(widget.info.details?.seasons, (
        series: widget.item.id,
        providerId: latest,
      ));
      if (location == null) {
        _back();
      } else {
        _bloc.add(_ReturnToList(location.season, latest));
      }
    } finally {
      _playing = false;
    }
  }

  @override
  void dispose() {
    _bloc.close();
    _return.dispose();
    _play.dispose();
    super.dispose();
  }

  void _back() => _bloc.add(_Up());
  @override
  Widget build(BuildContext context) => BlocBuilder<_SeriesBloc, _Selection>(
    bloc: _bloc,
    builder: (_, selection) {
      final season = selection.season;
      final episode = selection.episode;
      if (widget.shortcut case final shortcut?) {
        if (!widget.allowed(episode ?? shortcut.episode)) {
          return _episodeUnavailable(context);
        }
      }
      final details = widget.info.details;
      final seasons = details?.seasons;
      final rating = details?.rating ?? widget.item.rating;
      final facts = [
        details?.year ?? widget.item.year,
        if (rating != null) 'Rating $rating',
      ].whereType<String>().join(' · ');
      final metadata = [
        if (facts.isNotEmpty) facts,
        details?.summary ?? widget.item.summary,
      ].whereType<String>().join('\n');
      return GcBack(
        // Back from the initial episode list returns to its Home card.
        // The visible seasons action always opens the full season picker.
        onBack: season == null || (selection.direct && episode == null)
            ? null
            : _back,
        child: GcPanel(
          title: widget.item.title,
          child: GcForm(
            children: [
              if (season == null) ...[
                if (metadata.isNotEmpty) GcStatus(message: metadata),
                if (widget.info.busy)
                  const GcStatus(
                    message: 'Loading episodes…',
                    kind: GcStatusKind.loading,
                  ),
                if (widget.info.failed)
                  GcStatus(
                    message: seasons == null || seasons.isEmpty
                        ? 'Couldn’t load episodes.'
                        : 'Couldn’t update episodes. Saved episodes remain available.',
                    kind: GcStatusKind.error,
                  ),
                if (seasons != null && seasons.isEmpty)
                  const GcStatus(message: 'No episodes available.'),
                if (!widget.info.busy && seasons != null && seasons.isNotEmpty)
                  GcChoices(
                    key: const ValueKey('seasons'),
                    downToAction: widget.favourite != null,
                    restore: selection.restore,
                    entries: [
                      for (final s in seasons)
                        (
                          id: _seasonLabel(s),
                          label: _seasonLabel(s),
                          choose: () => _bloc.add(_ChooseSeason(s)),
                        ),
                    ],
                  ),
                if (widget.favourite case final action?) action,
                if (widget.info.failed)
                  GcButton(
                    label: 'Retry episodes',
                    autofocus: true,
                    kind: GcButtonKind.secondary,
                    onPressed: widget.refresh,
                  ),
              ] else ...[
                GcStatus(message: _seasonLabel(season)),
                if (episode == null)
                  GcChoices(
                    key: ValueKey(_seasonLabel(season)),
                    downToAction: selection.direct,
                    restore: selection.restore,
                    entries: [
                      for (final e in season.episodes)
                        (
                          id: e.id.providerId,
                          label: e.id.providerId == _lastWatched
                              ? 'Last watched · ${_episodeLabel(e)}'
                              : _episodeLabel(e),
                          choose: () {
                            _bloc.add(_ChooseEpisode(e));
                            GcFocus.afterLayout(
                              widget.supports(e) ? _play : _return,
                            );
                          },
                        ),
                    ],
                  )
                else ...[
                  GcStatus(message: _episodeLabel(episode)),
                  GcStatus(message: episode.summary ?? 'No summary available.'),
                  if (widget.supports(episode))
                    widget.viewingActions?.call(
                          widget.item,
                          episode,
                          _play,
                          () => widget.allowed(episode),
                          (restart) => _open(selection, restart),
                        ) ??
                        GcButton(
                          label: 'Play episode',
                          focusNode: _play,
                          onPressed: () => _open(selection),
                        ),
                ],
                GcButton(
                  label: episode == null
                      ? 'Back to seasons'
                      : 'Back to episodes',
                  focusNode: _return,
                  onPressed: _back,
                ),
              ],
            ],
          ),
        ),
      );
    },
  );
}
