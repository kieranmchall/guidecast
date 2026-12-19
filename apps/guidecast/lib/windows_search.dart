import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:library_data/search.dart';

/// Only the Windows installation opts into a session-owned search reader.
StoredSearch windowsSearch(LocalDatabase db) =>
    StoredSearch(db, session: openSearchSession(db));
