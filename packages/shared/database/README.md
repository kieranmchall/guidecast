# Local library storage

Inject the path to one application-private file into `GuidecastSession`. The host owns its lifetime and supplies the public `LocalDatabase` contract to repositories. One session owns the installation's file. Close the previous scope before reopening it. Reset the database on a confirmed account change.

The initial slice is a channel ID, group ID and display title. Only pass validated display text. Credentials, raw responses, artwork and media addresses have no storage fields. Title checks reject URL and credential patterns as a second line of defence. Favourites are separate, so a temporarily absent channel can recover its preference on return.

- Read up to 200 channels in ascending ID order, optionally within one group. Pass the last ID as the exclusive cursor. Restart paging on a catalogue change.
- Use one `beginCatalogue()` transaction. Stage batches of up to 500 records. A connection-local temporary table keeps staged rows invisible. Commit only after validating the complete import, including whether an empty result is expected. Use `rollback()` in a finally block for cancellation or parser errors. It is safe after commit.
- The broadcast stream carries invalidations after commit. A rollback is silent. A reset cancels any open transaction, removes both record families and notifies observers. Closing also invalidates outstanding transactions and ends the stream.
- Storage calls are synchronous. Yield between batches and keep large imports off the rendering path. The scale test checks correctness, not release-mode performance.

The SQLite adapter uses `sqlite3` and its hash-checked native assets. Building requires access to the package's GitHub release binaries. Schema version 2 separates the legacy inline favourite flag into a keyed table. Upgrade and publication use explicit SQLite transactions. A failed upgrade rolls back and closes the connection. Repair the underlying problem and retry. Never delete the original file to mask a failure or downgrade an unknown version.

Run `./tool/check.sh` for memory and temporary file contract tests, host consumers, boundary fixtures and the migration, reopen, publication failure and 20,000-channel checks. Mac CI also runs the SQLite suite and host tests. Minimum OS and device performance checks remain part of platform validation.
