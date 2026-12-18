part of 'catalogue_presentation.dart';

typedef _Selection = ({Season? season, Episode? episode, String? restore});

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
  _SeriesBloc() : super((season: null, episode: null, restore: null)) {
    on<_Browse>((event, emit) {
      switch (event) {
        case _ChooseSeason(:final season):
          if (state.season == null)
            emit((season: season, episode: null, restore: null));
        case _ChooseEpisode(:final episode):
          if (state.season?.episodes.contains(episode) == true)
            emit((season: state.season, episode: episode, restore: null));
        case _ReturnToList(:final season, :final id):
          emit((season: season, episode: null, restore: id));
        case _Up():
          final current = state;
          if (current.episode case final episode?) {
            emit((
              season: current.season,
              episode: null,
              restore: episode.id.providerId,
            ));
          } else if (current.season case final season?) {
            emit((season: null, episode: null, restore: _seasonLabel(season)));
          }
      }
    });
  }
}

class _SeriesView extends StatefulWidget {
  const _SeriesView({
    super.key,
    required this.item,
    required this.favourite,
    required this.supports,
    required this.play,
    required this.viewingActions,
    required this.allowed,
    required this.info,
    required this.refresh,
  });
  final Listing item;
  final Widget? favourite;
  final bool Function(Episode) supports;
  final Future<void> Function(Episode, bool, void Function(String)) play;
  final Widget Function(
    Listing,
    Episode?,
    FocusNode?,
    bool Function(),
    void Function(bool),
  )?
  viewingActions;
  final bool Function() allowed;
  final _Info info;
  final void Function() refresh;
  @override
  State<_SeriesView> createState() => _SeriesViewState();
}

class _SeriesViewState extends State<_SeriesView> {
  final _bloc = _SeriesBloc();
  final _return = FocusNode();
  final _play = FocusNode();
  bool _playing = false;
  Future<void> _open(Episode episode, [bool restart = false]) async {
    if (_playing || _bloc.state.episode != episode) return;
    _playing = true;
    try {
      var latest = episode.id.providerId;
      await widget.play(episode, restart, (id) => latest = id);
      if (!mounted || _bloc.state.episode != episode) return;
      for (final season in widget.info.details?.seasons ?? const <Season>[]) {
        if (season.episodes.any((e) => e.id.providerId == latest)) {
          _bloc.add(_ReturnToList(season, latest));
          return;
        }
      }
      _back();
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
        onBack: season == null ? null : _back,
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
                    restore: selection.restore,
                    entries: [
                      for (final e in season.episodes)
                        (
                          id: e.id.providerId,
                          label: _episodeLabel(e),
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
                          widget.allowed,
                          (restart) => _open(episode, restart),
                        ) ??
                        GcButton(
                          label: 'Play episode',
                          focusNode: _play,
                          onPressed: () => _open(episode),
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
