part of '../subtitle_matching.dart';

/// Identity belongs to the exact result, including two files whose public
/// descriptions are identical. No URL or account data is part of this type.
final class SubtitleFile {
  SubtitleFile(this.metadata);
  final SubtitleMetadata metadata;
}

/// A cancelled request cannot publish results even if an adapter ignores
/// cancellation. Only the editorial query crosses this boundary.
abstract interface class SubtitleDirectory {
  Future<List<SubtitleFile>> search(
    SubtitleMetadata query, {
    required Future<void> cancelled,
  });
}

/// Local, synchronous transfer to the consumer for the current tune. The
/// consumer must recheck current before any subsequent asynchronous effect.
typedef SubtitleReceiver = void Function(
  SubtitleFile file, {
  required Object selection,
  required int generation,
  required bool Function() current,
});

/// Prepare only the selected file, without changing playback. The returned
/// command is synchronous and must validate the original track binding again.
/// Neither bytes nor service-specific handles cross into the UI.
typedef SubtitleDownloader = Future<void Function()> Function(
  SubtitleFile file, {
  required Object selection,
  required int generation,
  required bool Function() current,
  required Future<void> cancelled,
});

abstract interface class SubtitlePlaybackAccess {
  bool canSearchSubtitles(int generation);
}

enum SubtitleSearchProblem implements Exception {
  unavailable('OS601'),
  title('OS602'),
  language('OS603'),
  year('OS604'),
  episode('OS605'),
  denied('OS606'),
  empty('OS607'),
  expired('OS608'),
  quota('OS609'),
  offline('OS610'),
  malformed('OS611'),
  timeout('OS612'),
  notConnected('OS613'),
  sessionChanged('OS614'),
  searchPrivate('OS615'),
  forbidden('OS616'),
  server('OS617'),
  redirect('OS618'),
  sessionInaccessible('OS621'),
  sessionDenied('OS622'),
  sessionStorage('OS623'),
  sessionInvalid('OS624'),
  sessionCleanup('OS625'),
  sessionClosed('OS626'),
  sessionUnknown('OS629'),
  archiveCheckUnknown('OS630'),
  archiveCheckInvalid('OS631'),
  archiveCheckBusy('OS632'),
  archiveCheckClosed('OS633'),
  archiveCheckFinished('OS634'),
  archiveCheckStorage('OS635'),
  archiveCheckMigration('OS636'),
  unknown('OS699'),
  stale('OS701'),
  noReceiver('OS702'),
  selectionDenied('OS703'),
  downloadExpired('OS710'),
  downloadQuota('OS711'),
  downloadOffline('OS712'),
  downloadMissing('OS713'),
  downloadTimeout('OS714'),
  downloadSize('OS715'),
  downloadEmpty('OS716'),
  downloadInvalid('OS717'),
  downloadInterrupted('OS718'),
  downloadUnknown('OS719'),
  downloadPrivate('OS720'),
  transfer('OS799'),
  fileSize('OS801'),
  fileEncoding('OS802'),
  fileSyntax('OS803'),
  fileTiming('OS804'),
  fileEmpty('OS805'),
  fileText('OS806'),
  fileStale('OS807'),
  fileUnsupported('OS808'),
  fileLimit('OS809'),
  fileAllocation('OS810'),
  fileRegistration('OS811'),
  fileReader('OS812'),
  fileLoad('OS813'),
  fileRestoreReader('OS814'),
  fileTrack('OS815'),
  fileDelay('OS816'),
  fileSelection('OS817'),
  fileUnknown('OS899'),
  fileMissing('OS818'),
  fileRead('OS819'),
  lookupRevoked('OS832'),
  sourceRetired('OS833'),
  restorePrivate('OS834'),
  fileChanged('OS822'),
  fileUnconfirmed('OS823'),
  restoreOff('OS824'),
  restoreOffUnconfirmed('OS825'),
  readChoiceUnknown('OS900'),
  readChoiceInvalid('OS901'),
  readChoiceBusy('OS902'),
  readChoiceClosed('OS903'),
  readChoiceFinished('OS904'),
  readChoiceStorage('OS905'),
  readChoiceMigration('OS906'),
  readChoiceDenied('OS907'),
  saveChoiceUnknown('OS910'),
  saveChoiceInvalid('OS911'),
  saveChoiceBusy('OS912'),
  saveChoiceClosed('OS913'),
  saveChoiceFinished('OS914'),
  saveChoiceStorage('OS915'),
  saveChoiceMigration('OS916'),
  saveChoiceDenied('OS917'),
  archiveCleanup('OS920'),
  archiveWrite('OS921');

  const SubtitleSearchProblem(this.code);
  final String code;
}

/// Keep the shown rate and the value checked for private echoes identical.
String? subtitleFrameRate(double? fps) {
  return fps != null && fps.isFinite && fps > 0 && fps < 1000
      ? fps.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '')
      : null;
}

/// Only bounded display metadata is eligible for a query or a result label.
/// Drop paths, URI schemes, query strings, markup and control characters.
String subtitleText(String? text) {
  if (text == null || text.length > 180 || _unsafe.hasMatch(text)) return '';
  return text.trim().replaceAll(_spaces, ' ');
}

final _unsafe = RegExp(
  r'[/\\@%#=<>\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]|www\.|(?:https?|file|data):',
  caseSensitive: false,
);

bool subtitleLanguage(String language) =>
    language.length <= 35 && _language.hasMatch(language.toLowerCase());

/// Keep provider IDs and feed labels out of the request. A correction to the
/// title or numbering retires stale identity hints, even for the same tune.
SubtitleMetadata subtitleQuery({
  required SubtitleMetadata initial,
  required String title,
  required String language,
  String year = '',
  String season = '',
  String episode = '',
  String episodeTitle = '',
}) {
  final name = subtitleSearchTitle(subtitleText(title));
  final code = language.trim().toLowerCase();
  if (name.isEmpty) throw SubtitleSearchProblem.title;
  if (!subtitleLanguage(code)) throw SubtitleSearchProblem.language;
  final tv = initial.media == SubtitleMedia.episode;
  int? number(String text) => RegExp(r'^[0-9]{1,5}$').hasMatch(text.trim())
      ? int.tryParse(text.trim())
      : null;
  final date = tv ? null : number(year);
  if (!tv &&
      year.trim().isNotEmpty &&
      (date == null || date < 1 || date > 9999)) {
    throw SubtitleSearchProblem.year;
  }
  final part = subtitleText(episodeTitle);
  final s = number(season), n = number(episode);
  final sameTitle = _normal(name) == _normal(initial.title);
  final pair = s == null || n == null || n < 1 ? null : (s, n);
  final sameEpisode =
      sameTitle &&
      pair == initial.number &&
      _normal(part) == _normal(initial.episodeTitle);
  if (tv &&
      ((part.isEmpty && episodeTitle.trim().isNotEmpty) ||
          (pair == null &&
              !(season.trim().isEmpty &&
                  episode.trim().isEmpty &&
                  sameEpisode &&
                  initial.episodeId?._valid == true)))) {
    throw SubtitleSearchProblem.episode;
  }
  SubtitleId? key(SubtitleId? id) => id?._valid == true ? id : null;
  final sameItem = tv ? sameEpisode : sameTitle && date == initial.year;
  final alternate = subtitleText(initial.alternate);
  final release = subtitleText(initial.release);
  return SubtitleMetadata(
    initial.media,
    name,
    language: code,
    year: date,
    number: tv ? pair : null,
    episodeTitle: tv && part.isNotEmpty ? part : null,
    alternate: sameItem && alternate.isNotEmpty ? alternate : null,
    movieId: !tv && sameItem ? key(initial.movieId) : null,
    seriesId: tv && sameTitle ? key(initial.seriesId) : null,
    episodeId: tv && sameItem ? key(initial.episodeId) : null,
    release: sameItem && release.isNotEmpty ? release : null,
    framesPerSecond: initial.framesPerSecond,
  );
}
