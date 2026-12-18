part of '../playback_data.dart';

/// Bridge a selected result to a prepared file held privately by the adapter.
/// Only the exact result object may identify the bytes. The reader is local
/// and synchronous. Never perform network or filesystem I/O in this callback.
extension PreparedSubtitles on XtreamOnDemandSession {
  SubtitleReceiver preparedSubtitles(
    List<int>? Function(SubtitleFile) read,
  ) => (file, {required selection, required generation, required current}) {
    final binding = _tracks;
    void validate() {
      if (binding == null ||
          !identical(binding, _tracks) ||
          !identical(selection, _corrections?._item.selectionToken) ||
          generation != binding.event.generation ||
          !binding.active()) {
        throw SubtitleSearchProblem.fileStale;
      }
      if (!current() || !canSearchSubtitles(generation)) {
        throw SubtitleSearchProblem.selectionDenied;
      }
    }

    validate();
    final engine = _engine;
    if (engine is! SubtitleAttachment)
      throw SubtitleSearchProblem.fileUnsupported;
    final List<int>? source;
    try {
      source = read(file);
    } catch (_) {
      throw SubtitleSearchProblem.fileRead;
    }
    validate();
    if (source == null) throw SubtitleSearchProblem.fileMissing;
    try {
      final document = SubtitleDocument.subRip(source);
      validate();
      (engine as SubtitleAttachment).attachSubtitle(
        document,
        expected: binding!.event,
      );
    } on SubtitleSearchProblem {
      rethrow;
    } on SubtitleLoadFailure catch (error) {
      throw switch (error) {
        SubtitleLoadFailure.size => SubtitleSearchProblem.fileSize,
        SubtitleLoadFailure.encoding => SubtitleSearchProblem.fileEncoding,
        SubtitleLoadFailure.syntax => SubtitleSearchProblem.fileSyntax,
        SubtitleLoadFailure.timing => SubtitleSearchProblem.fileTiming,
        SubtitleLoadFailure.empty => SubtitleSearchProblem.fileEmpty,
        SubtitleLoadFailure.text => SubtitleSearchProblem.fileText,
        SubtitleLoadFailure.stale => SubtitleSearchProblem.fileStale,
        SubtitleLoadFailure.unsupported =>
          SubtitleSearchProblem.fileUnsupported,
        SubtitleLoadFailure.limit => SubtitleSearchProblem.fileLimit,
        SubtitleLoadFailure.allocation => SubtitleSearchProblem.fileAllocation,
        SubtitleLoadFailure.registration =>
          SubtitleSearchProblem.fileRegistration,
        SubtitleLoadFailure.reader => SubtitleSearchProblem.fileReader,
        SubtitleLoadFailure.load => SubtitleSearchProblem.fileLoad,
        SubtitleLoadFailure.restoreReader =>
          SubtitleSearchProblem.fileRestoreReader,
        SubtitleLoadFailure.track => SubtitleSearchProblem.fileTrack,
        SubtitleLoadFailure.delay => SubtitleSearchProblem.fileDelay,
        SubtitleLoadFailure.selection => SubtitleSearchProblem.fileSelection,
        SubtitleLoadFailure.unknown => SubtitleSearchProblem.fileUnknown,
      };
    } catch (_) {
      throw SubtitleSearchProblem.fileUnknown;
    }
  };
}
