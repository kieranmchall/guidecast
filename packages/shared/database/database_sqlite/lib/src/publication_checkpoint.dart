import 'dart:async';

import 'package:database_core/database_core.dart';

/// Per-handle coordination, internal to the adapter. No grants, queries,
/// results or SQLite objects enter this registry or the writer isolate.
abstract interface class SnapshotOwner {
  SnapshotReaders get readers;
}

final class SnapshotReaders {
  final _active = <SnapshotRead>{};
  bool get hasActive => _active.isNotEmpty;

  SnapshotRead begin() {
    final read = SnapshotRead._(this);
    _active.add(read);
    return read;
  }

  void drain(Future<void> writer, void Function() ready) {
    final pending = _active.toList();
    var remaining = pending.length;
    if (remaining == 0) return ready();
    for (final read in pending) {
      read._invalidated = true;
      read._writers[writer] = () {
        if (--remaining == 0) ready();
      };
    }
    // A slow reader can outlast the writer's deadline. Detach that writer
    // without reviving the stale result or retaining an expired reply port.
    unawaited(
      writer.then((_) {
        for (final read in pending) {
          read._writers.remove(writer);
        }
      }),
    );
  }
}

final class SnapshotRead {
  SnapshotRead._(this._owner);
  final SnapshotReaders _owner;
  final _writers = <Future<void>, void Function()>{};
  bool _invalidated = false;
  bool get invalidated => _invalidated;

  Future<T> run<T>(Future<T> Function() readAndClose) async {
    final T result;
    try {
      result = await readAndClose();
    } finally {
      _owner._active.remove(this);
      for (final release in _writers.values) {
        release();
      }
    }
    // The owner already issued the commit invalidation before draining.
    // A retry can read the committed WAL while the writer copies pages.
    if (invalidated) throw DatabaseFailure.finished;
    return result;
  }
}
