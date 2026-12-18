part of '../playback_data.dart';

/// Bridge a selected result to a prepared file held privately by the adapter.
/// Only the exact result object may identify the bytes. The reader is local
/// and synchronous. Never perform network or filesystem I/O in this callback.
extension PreparedSubtitles on XtreamOnDemandSession {
  SubtitleReceiver preparedSubtitles(List<int>? Function(SubtitleFile) read) =>
      (file, {required selection, required generation, required current}) {
        final binding = _tracks;
        final saved = _saved;
        final revision = saved?.revision;
        void validate() {
          if (binding == null ||
              !identical(binding, _tracks) ||
              revision != saved?.revision ||
              !identical(selection, _corrections?._item.selectionToken) ||
              generation != binding.event.generation ||
              !binding.active()) {
            throw SubtitleSearchProblem.fileStale;
          }
          if (!current() || !canSearchSubtitles(generation)) {
            throw SubtitleSearchProblem.selectionDenied;
          }
        }

        final digest = _attachPrepared(
          _engine,
          () => read(file),
          validate,
          expected: binding?.event,
          identify: saved != null && binding?.event.videoFingerprint != null,
        );
        if (digest != null && identical(binding, _tracks)) {
          saved?.selected(binding!, digest: digest);
        }
      };
}

String? _attachPrepared(
  PlayerEngine engine,
  List<int>? Function() read,
  void Function() validate, {
  required TracksChanged? expected,
  required bool identify,
  String? expectedDigest,
}) {
  if (expected == null) throw SubtitleSearchProblem.fileStale;
  validate();
  if (engine is! SubtitleAttachment ||
      (identify && engine is! SubtitleIdentity)) {
    throw SubtitleSearchProblem.fileUnsupported;
  }
  final List<int>? source;
  try {
    source = read();
  } catch (_) {
    validate();
    throw SubtitleSearchProblem.fileRead;
  }
  validate();
  if (source == null) throw SubtitleSearchProblem.fileMissing;
  try {
    final document = SubtitleDocument.subRip(source);
    final digest = identify
        ? (engine as SubtitleIdentity).subtitleFileDigest(document)
        : null;
    validate();
    if (expectedDigest != null && digest != expectedDigest) {
      throw SubtitleSearchProblem.fileChanged;
    }
    (engine as SubtitleAttachment).attachSubtitle(document, expected: expected);
    return digest;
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
      SubtitleLoadFailure.unsupported => SubtitleSearchProblem.fileUnsupported,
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
}
