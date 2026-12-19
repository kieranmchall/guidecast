import 'dart:io';

import 'package:database_core/database_core.dart';
import 'package:library_domain/search.dart';

// Only these values cross the AOT child's diagnostic channel. In particular,
// don't infer a cause from a thrown object's text or an OS error message.
enum ScalePhase {
  start,
  populate,
  verifySeed,
  home,
  open,
  readerStartup,
  baseline,
  refresh,
  postRefresh,
  readerShutdown,
  verifyRefresh,
  close,
  cleanup,
}

enum ScaleCheck implements Exception {
  home,
  catalogue,
  guide,
  visibleGuide,
  searchPage, // Accept the original AOT diagnostic from earlier runs.
  searchMalformed,
  searchPostRefreshTitle,
  searchAccessDenied,
  searchReplacementRejected,
  snapshotTimings,
  noOverlap,
}

String scaleCause(Object error) => switch (error) {
  SearchFailure failure => 'search-${failure.code}',
  DatabaseFailure failure => 'database-${failure.name}',
  ScaleCheck failure => 'check-${failure.name}',
  FileSystemException() => 'filesystem',
  _ => 'unknown',
};

final scaleCauses = {
  for (final failure in SearchFailure.values) scaleCause(failure),
  for (final failure in DatabaseFailure.values) scaleCause(failure),
  for (final failure in ScaleCheck.values) scaleCause(failure),
  'filesystem',
  'unknown',
};
