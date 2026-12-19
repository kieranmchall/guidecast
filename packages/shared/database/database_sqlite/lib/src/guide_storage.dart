import 'package:database_core/database_core.dart';
import 'package:sqlite3/sqlite3.dart';

/// A lock can affect reads as well as writes. Report exhausted storage only
/// for writes and never send a driver exception across the adapter boundary.
Exception guideStorageError(int resultCode, {required bool writing}) =>
    switch (resultCode) {
      SqlError.SQLITE_FULL when writing => GuideWriteFailure.full,
      SqlError.SQLITE_BUSY || SqlError.SQLITE_LOCKED => DatabaseFailure.busy,
      _ => DatabaseFailure.storage,
    };

T guideRead<T>(T Function() operation) => _access(operation, writing: false);
T guideWrite<T>(T Function() operation) => _access(operation, writing: true);

T _access<T>(T Function() operation, {required bool writing}) {
  try {
    return operation();
  } on SqliteException catch (error) {
    throw guideStorageError(error.resultCode, writing: writing);
  } on DatabaseFailure {
    rethrow;
  } catch (_) {
    throw DatabaseFailure.storage;
  }
}
