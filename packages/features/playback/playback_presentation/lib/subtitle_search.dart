part of 'playback_presentation.dart';

String _searchIssue(SubtitleSearchProblem error) {
  final message = switch (error) {
    SubtitleSearchProblem.unavailable => 'OpenSubtitles search is unavailable in this build. Go back to the track menu.',
    SubtitleSearchProblem.title => 'Enter a title without links or file paths.',
    SubtitleSearchProblem.language => 'Enter a language code such as en or fr.',
    SubtitleSearchProblem.year => 'Correct the year or leave it empty.',
    SubtitleSearchProblem.episode =>
      'Check the episode title and numbers. Use season 0 for specials.',
    SubtitleSearchProblem.denied || SubtitleSearchProblem.selectionDenied =>
      'Access changed. Return to the library.',
    SubtitleSearchProblem.empty => 'No matches. Check the title, language and episode details and search again.',
    SubtitleSearchProblem.expired =>
      'Sign-in expired. Reconnect OpenSubtitles in Settings.',
    SubtitleSearchProblem.quota => 'Search limit reached. Try again later.',
    SubtitleSearchProblem.offline => 'Check your connection and try again.',
    SubtitleSearchProblem.malformed =>
      'Unexpected search response. Try again later.',
    SubtitleSearchProblem.timeout => 'Search timed out. Try again.',
    SubtitleSearchProblem.notConnected =>
      'Connect OpenSubtitles in Settings, then search again.',
    SubtitleSearchProblem.searchPrivate =>
      'Search results contained private data. Try again later.',
    SubtitleSearchProblem.forbidden =>
      'OpenSubtitles denied this search. Check account access in Settings.',
    SubtitleSearchProblem.server =>
      'OpenSubtitles had a server error. Try again later.',
    SubtitleSearchProblem.redirect =>
      'OpenSubtitles redirected the search. Go back and try later.',
    SubtitleSearchProblem.sessionChanged =>
      'OpenSubtitles session changed. Check Settings and search again.',
    SubtitleSearchProblem.sessionInaccessible =>
      'Unlock secure storage and search again.',
    SubtitleSearchProblem.sessionDenied =>
      'Allow secure storage access and search again.',
    SubtitleSearchProblem.sessionStorage =>
      'Cannot read OpenSubtitles sign-in. Check secure storage and try again.',
    SubtitleSearchProblem.sessionInvalid => 'Invalid saved sign-in. Reconnect or disconnect OpenSubtitles in Settings.',
    SubtitleSearchProblem.sessionCleanup =>
      'Finish resetting Guidecast before signing in again.',
    SubtitleSearchProblem.sessionClosed =>
      'Secure storage closed. Reopen Guidecast and try again.',
    SubtitleSearchProblem.sessionUnknown =>
      'Cannot check OpenSubtitles sign-in. Try again later.',
    SubtitleSearchProblem.archiveCheckBusy =>
      'Subtitle storage is busy. Search again shortly.',
    SubtitleSearchProblem.archiveCheckUnknown ||
    SubtitleSearchProblem.archiveCheckInvalid ||
    SubtitleSearchProblem.archiveCheckClosed ||
    SubtitleSearchProblem.archiveCheckFinished ||
    SubtitleSearchProblem.archiveCheckStorage ||
    SubtitleSearchProblem.archiveCheckMigration =>
      'Cannot check saved subtitle access. Reopen Guidecast and retry.',
    SubtitleSearchProblem.unknown => 'Search failed. Try again later.',
    SubtitleSearchProblem.stale => 'Results changed. Search again.',
    SubtitleSearchProblem.noReceiver =>
      'This player cannot use external subtitles. Go back to the track menu.',
    SubtitleSearchProblem.downloadExpired => 'Sign-in expired. Reconnect OpenSubtitles in Settings, then search again and choose a file.',
    SubtitleSearchProblem.downloadQuota =>
      'Download limit reached. Try again later.',
    SubtitleSearchProblem.downloadOffline =>
      'Can’t download while offline. Check your connection and search again.',
    SubtitleSearchProblem.downloadMissing =>
      'This download is unavailable. Search for another file.',
    SubtitleSearchProblem.downloadTimeout =>
      'Download timed out. Search again.',
    SubtitleSearchProblem.downloadSize =>
      'Download too large. Search for a smaller file.',
    SubtitleSearchProblem.downloadEmpty =>
      'Download was empty. Search for another file.',
    SubtitleSearchProblem.downloadInvalid =>
      'Invalid download data. Search for another file.',
    SubtitleSearchProblem.downloadInterrupted =>
      'Download interrupted. Check your connection and search again.',
    SubtitleSearchProblem.downloadPrivate =>
      'Download contained private data. Search for another file.',
    SubtitleSearchProblem.downloadUnknown =>
      'Download failed. Search again to try another file.',
    SubtitleSearchProblem.transfer =>
      'Could not pass the selection to the player. Search again.',
    SubtitleSearchProblem.fileSize =>
      'This subtitle file exceeds player limits. Choose a smaller file.',
    SubtitleSearchProblem.fileEncoding =>
      'Use a UTF-8 subtitle file. Search again.',
    SubtitleSearchProblem.fileSyntax =>
      'This file is not a supported SubRip file. Try another result.',
    SubtitleSearchProblem.fileTiming =>
      'This file has invalid or overlapping cues. Try another result.',
    SubtitleSearchProblem.fileEmpty =>
      'This file contains empty captions. Choose another file.',
    SubtitleSearchProblem.fileText =>
      'This file contains unsupported formatting. Choose plain text subtitles.',
    SubtitleSearchProblem.fileStale =>
      'The current track changed. Open the track menu and search again.',
    SubtitleSearchProblem.fileUnsupported =>
      'This player cannot attach subtitles now. Return to tracks.',
    SubtitleSearchProblem.fileLimit =>
      'Track limit reached. Choose an existing track.',
    SubtitleSearchProblem.fileAllocation =>
      'Not enough memory for these subtitles. Try a smaller file.',
    SubtitleSearchProblem.fileRegistration =>
      'Could not prepare the subtitle input. Return to tracks.',
    SubtitleSearchProblem.fileReader =>
      'Could not start the subtitle reader. Return to tracks.',
    SubtitleSearchProblem.fileLoad =>
      'The player could not read this file. Try another result.',
    SubtitleSearchProblem.fileRestoreReader =>
      'Could not restore the video reader. Stop and reopen the video.',
    SubtitleSearchProblem.fileTrack =>
      'The new subtitle track could not be identified. Return to tracks.',
    SubtitleSearchProblem.fileDelay =>
      'Unable to clear the subtitle delay. Reset timing, then try again.',
    SubtitleSearchProblem.fileSelection =>
      'The player could not select these subtitles. Return to tracks.',
    SubtitleSearchProblem.fileUnknown =>
      'Could not load subtitles. Return to tracks.',
    SubtitleSearchProblem.fileMissing =>
      'The selected subtitle file is unavailable. Search again.',
    SubtitleSearchProblem.fileChanged =>
      'Saved subtitles changed. Search again.',
    SubtitleSearchProblem.fileUnconfirmed =>
      'Subtitle change not confirmed. Check the selected track.',
    SubtitleSearchProblem.restoreOff =>
      'Couldn’t restore Subtitles off. Choose it again.',
    SubtitleSearchProblem.restoreOffUnconfirmed =>
      'Check the picture and choose Subtitles off again.',
    SubtitleSearchProblem.readChoiceDenied ||
    SubtitleSearchProblem.saveChoiceDenied =>
      'Subtitle access changed. Return to the library.',
    SubtitleSearchProblem.readChoiceBusy =>
      'Subtitle preferences busy. Search again or retry later.',
    SubtitleSearchProblem.saveChoiceBusy =>
      'Subtitle preferences busy. Select the track again later.',
    SubtitleSearchProblem.readChoiceInvalid ||
    SubtitleSearchProblem.readChoiceClosed ||
    SubtitleSearchProblem.readChoiceFinished ||
    SubtitleSearchProblem.readChoiceMigration ||
    SubtitleSearchProblem.readChoiceStorage ||
    SubtitleSearchProblem.readChoiceUnknown =>
      'Cannot read subtitle preference. Search again.',
    SubtitleSearchProblem.saveChoiceInvalid ||
    SubtitleSearchProblem.saveChoiceClosed ||
    SubtitleSearchProblem.saveChoiceFinished ||
    SubtitleSearchProblem.saveChoiceMigration ||
    SubtitleSearchProblem.saveChoiceStorage ||
    SubtitleSearchProblem.saveChoiceUnknown =>
      'Subtitle preference not saved. Check storage and select again.',
    SubtitleSearchProblem.archiveCleanup =>
      'Selection saved. Could not remove the old file. Check storage.',
    SubtitleSearchProblem.archiveWrite => 'Selection saved. Could not keep the file. Check storage and search again.',
    SubtitleSearchProblem.lookupRevoked =>
      'Subtitle account changed. Check Settings and search again.',
    SubtitleSearchProblem.restorePrivate =>
      'Saved subtitles contained private data. Search again.',
    SubtitleSearchProblem.sourceRetired => 'Saved subtitles disabled. Reopen Guidecast and check OpenSubtitles in Settings.',
    SubtitleSearchProblem.fileRead =>
      'Could not retrieve the selected file. Search again.',
  };
  return '$message (${error.code})';
}

String _details(SubtitleOffer offer) {
  final note = switch (offer.review) {
    null => 'Likely match',
    SubtitleReview.renumberedSpecial => 'Check numbering',
    SubtitleReview.unverifiedItem => 'Check title',
    SubtitleReview.unverifiedSeries => 'Check series',
    SubtitleReview.unverifiedYear => 'Check year',
    SubtitleReview.release => 'Check release',
    SubtitleReview.frameRate => 'Check frame rate',
    SubtitleReview.tie => 'Multiple versions',
    SubtitleReview.alternative => 'Alternative version',
  };
  return [
    if (offer.review != null) 'Uncertain',
    note,
    offer.language,
    if (offer.year case final year?) '$year',
    if (offer.number case (final season, final episode)) 'S$season E$episode',
    offer.release.isEmpty ? 'Unknown release' : offer.release,
    if (offer.frameRate case final rate?) '$rate fps',
    if (offer.hearingImpaired case final hi?)
      hi ? 'Hearing-impaired captions' : 'Standard subtitles',
  ].join(' · ');
}

final class _SearchView {
  const _SearchView({this.problem, this.offers = const []})
    : busy = false,
      downloading = false;
  // The pending view also identifies this request across edits and retries.
  _SearchView.pending({this.downloading = false})
    : busy = true,
      problem = null,
      offers = const [];
  final bool busy, downloading;
  final SubtitleSearchProblem? problem;
  final List<SubtitleOffer> offers;
}

final class _SearchCubit extends Cubit<_SearchView> {
  _SearchCubit(this.lookup)
    : super(
        _SearchView(
          problem: lookup.available ? null : SubtitleSearchProblem.unavailable,
        ),
      );

  final SubtitleLookup lookup;
  late String title = lookup.initial.title;
  late String language = lookup.initial.language;
  late String year = lookup.initial.year?.toString() ?? '';
  late String season = lookup.season?.toString() ?? '';
  late String episode = lookup.episode?.toString() ?? '';
  late String episodeTitle = lookup.initial.episodeTitle ?? '';

  void edit() {
    if (isClosed || !lookup.available) return;
    lookup.cancel();
    emit(const _SearchView());
  }

  Future<void> submit() async {
    if (isClosed || state.busy) return;
    final pending = _SearchView.pending();
    emit(pending);
    try {
      final offers = await lookup.search(
        title: title,
        language: language,
        year: year,
        season: season,
        episode: episode,
        episodeTitle: episodeTitle,
      );
      if (!isClosed && state == pending && offers != null) {
        emit(_SearchView(offers: offers));
      }
    } on SubtitleSearchProblem catch (error) {
      if (!isClosed && state == pending) emit(_SearchView(problem: error));
    }
  }

  Future<bool> choose(SubtitleOffer offer) async {
    if (isClosed || !state.offers.contains(offer)) return false;
    final pending = _SearchView.pending(downloading: true);
    emit(pending);
    try {
      final chosen = await lookup.chooseAsync(offer);
      if (isClosed || state != pending) return false;
      if (!chosen) emit(const _SearchView());
      return chosen;
    } on SubtitleSearchProblem catch (error) {
      if (!isClosed && state == pending) emit(_SearchView(problem: error));
      return false;
    }
  }

  @override
  Future<void> close() {
    lookup.close();
    return super.close();
  }
}

class _SubtitleSearch extends StatefulWidget {
  const _SubtitleSearch({
    super.key,
    required this.lookup,
    required this.back,
    required this.chosen,
  });
  final SubtitleLookup lookup;
  final void Function() back, chosen;

  @override
  State<_SubtitleSearch> createState() => _SubtitleSearchState();
}

class _SubtitleSearchState extends State<_SubtitleSearch> {
  late final _bloc = _SearchCubit(widget.lookup);
  final _search = FocusNode(), _first = FocusNode(), _back = FocusNode();

  @override
  void initState() {
    super.initState();
    GcFocus.afterLayout(widget.lookup.available ? _search : _back);
  }

  @override
  void dispose() {
    _bloc.close();
    _back.dispose();
    _first.dispose();
    _search.dispose();
    super.dispose();
  }

  Widget _field(String label, String value, void Function(String) update) =>
      GcTextField(
        label: label,
        initialValue: value,
        onChanged: !widget.lookup.available
            ? null
            : (text) {
                update(text);
                _bloc.edit();
              },
      );

  @override
  Widget build(BuildContext context) {
    final tv = widget.lookup.initial.media == SubtitleMedia.episode;
    return GcPage(
      title: 'Search OpenSubtitles',
      body: BlocConsumer<_SearchCubit, _SearchView>(
        bloc: _bloc,
        listener: (_, view) {
          if (view.offers.isNotEmpty) GcFocus.afterLayout(_first);
          if (view.problem != null || view.downloading) {
            GcFocus.afterLayout(_search);
          }
        },
        builder: (_, view) => GcSections(
          primary: GcForm(
            children: [
              if (widget.lookup.available)
                GcButton(
                  label: view.downloading
                      ? 'Cancel download'
                      : view.busy
                      ? 'Cancel search'
                      : 'Search',
                  focusNode: _search,
                  onPressed: view.busy ? _bloc.edit : _bloc.submit,
                ),
              _field(
                tv ? 'Series title' : 'Movie title',
                _bloc.title,
                (v) => _bloc.title = v,
              ),
              _field(
                'Language code',
                _bloc.language,
                (v) => _bloc.language = v,
              ),
              if (tv) ...[
                _field('Season', _bloc.season, (v) => _bloc.season = v),
                _field('Episode', _bloc.episode, (v) => _bloc.episode = v),
                _field(
                  'Episode title',
                  _bloc.episodeTitle,
                  (v) => _bloc.episodeTitle = v,
                ),
              ] else
                _field('Year (optional)', _bloc.year, (v) => _bloc.year = v),
            ],
          ),
          secondary: GcPanel(
            title: 'Subtitle files',
            child: GcForm(
              children: [
                GcButton(
                  label: 'Back to tracks',
                  kind: GcButtonKind.secondary,
                  focusNode: _back,
                  onPressed: widget.back,
                ),
                if (view.problem case final issue?)
                  GcStatus(
                    message: _searchIssue(issue),
                    kind: GcStatusKind.error,
                  )
                else if (view.busy)
                  GcStatus(
                    message: view.downloading
                        ? 'Downloading subtitles…'
                        : 'Searching…',
                    kind: GcStatusKind.loading,
                  )
                else if (view.offers.isEmpty)
                  const GcStatus(
                    message: 'Check the details, then search for subtitles.',
                  ),
                for (final offer in view.offers) ...[
                  GcStatus(message: _details(offer)),
                  GcButton(
                    key: ValueKey(offer),
                    focusNode: offer == view.offers.first ? _first : null,
                    label: 'Choose file ${offer.position}',
                    kind: GcButtonKind.secondary,
                    onPressed: () async {
                      if (await _bloc.choose(offer) && mounted) widget.chosen();
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
