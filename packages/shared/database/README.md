# Local library storage

Inject the path to one application-private file into `GuidecastSession`. The host owns its lifetime and supplies the public `LocalDatabase` contract to repositories. One session owns the installation's file. Close the previous scope before reopening it. Reset the database on a confirmed account change.

Use `beginSection(kind)` to stage ordered groups, listings and many-to-many memberships. Each publication replaces only that family. Display metadata can include a safe static image reference. Never pass credentials, raw payloads or media addresses. Use `count(kind)` to distinguish missing data from a committed empty list. Page through groups and listings in original provider order with `LibraryPage`, using the number already read as the offset.

The original channel cursor and favourites operate on positive numeric live channel IDs. Use the section API for opaque IDs and all other families. Favourites are separate, so a temporarily absent channel can recover its preference on return.

- Read up to 200 channels in ascending ID order, optionally within one group. Pass the last ID as the exclusive cursor. Restart paging on a catalogue change.
- Use one transaction at a time. The original `beginCatalogue()` API now targets the same live store. Stage batches of up to 500 records. A connection-local temporary table keeps staged rows invisible. Commit only after validating the complete import, including whether an empty result is expected. Use `rollback()` in a finally block for cancellation or parser errors. It is safe after commit.
- The broadcast stream carries invalidations after commit. A rollback is silent. A reset cancels any open transaction, removes all sections and preferences and notifies observers. Closing also invalidates outstanding transactions and ends the stream.
- Use `beginLoad(kind)` for provider imports and await each batch before finishing. SQLite stages and publishes in a worker isolate on a dedicated connection. WAL keeps the last committed snapshot readable. Rollback cancels queued work until commit is dispatched. Reset reports busy during an in-flight commit. The bounded local queries and original transaction API remain synchronous. The scale test checks correctness, not release-mode performance.

The SQLite adapter uses `sqlite3` and its hash-checked native assets. Building requires access to the package's GitHub release binaries. Schema version 2 separates the legacy inline favourite flag into a keyed table. Version 3 preserves live channels, adds order and membership indexes, and tracks successful publications per family. Upgrade and publication use explicit SQLite transactions. A failed upgrade rolls back and closes the connection. Repair the underlying problem and retry. Never delete the original file to mask a failure or downgrade an unknown version.

Run `./tool/check.sh` for memory and temporary file contract tests, host consumers, boundary fixtures and the migration, reopen, publication failure and 20,000-channel checks. Mac CI also runs the SQLite suite and host tests. Minimum OS and device performance checks remain part of platform validation.
