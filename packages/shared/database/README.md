# Local library storage

Inject the path to one application-private file into `GuidecastSession`. The host owns its lifetime and supplies the public `LocalDatabase` contract to repositories. One session owns the installation's file. Close the previous scope before reopening it. Reset the database on a confirmed account change.

Use `beginSection(kind)` to stage ordered groups, listings and many-to-many memberships. Each publication replaces only that family. Display metadata can include a safe static image reference. Never pass credentials, raw payloads or media addresses. Use `count(kind)` to distinguish missing data from a committed empty list. Page through groups and listings in original provider order with `LibraryPage`, using the number already read as the offset.

The original channel cursor operates on positive numeric live channel IDs. Use the section API for opaque IDs and all other families. Saved preferences use `LibraryKey` with family and provider ID. They survive renames, reordering and temporary removal. Supply the successful publication time to `finish`. The upsert, membership changes, item count and UTC timestamp commit together.

- Read up to 200 channels in ascending ID order, optionally within one group. Pass the last ID as the exclusive cursor. Restart paging on a catalogue change.
- Use one transaction at a time. The original `beginCatalogue()` API now targets the same live store. Stage batches of up to 500 records. A connection-local temporary table keeps staged rows invisible. Commit only after validating the complete import, including whether an empty result is expected. Use `rollback()` in a finally block for cancellation or parser errors. It is safe after commit.
- The broadcast stream carries invalidations after commit. A rollback is silent. A reset cancels any open transaction, removes all sections and preferences and notifies observers. Closing also invalidates outstanding transactions and ends the stream.
- Use `beginLoad(kind)` for provider imports and await each batch before finishing. SQLite stages and publishes in a worker isolate on a dedicated connection. WAL keeps the last committed snapshot readable. Rollback cancels queued work until commit is dispatched. Reset reports busy during an in-flight commit. The bounded local queries and original transaction API remain synchronous. The scale test checks correctness, not release-mode performance.

The SQLite adapter uses `sqlite3` and its hash-checked native assets. Building requires access to the package's GitHub release binaries. Schema version 2 separates the legacy inline favourite flag into a keyed table. Version 3 preserves live channels, adds order and membership indexes, and tracks successful publications per family. Version 4 scopes favourites to their family and adds a nullable last-success time. Existing rows have no known update time until the next successful refresh. Upgrade and publication use explicit SQLite transactions. A failed upgrade rolls back and closes the connection. Repair the underlying problem and retry. Never delete the original file to mask a failure or downgrade an unknown version.

## Movie and episode progress

Schema 12 adds local watch positions and completed items. Use the database handle’s `progress` store with `ProgressKey.movie(movieId)` or `ProgressKey.episode(seriesId, episodeId)`. A single lookup returns a positive position with a UTC timestamp, a watched marker without a position, or null. Live channels have no progress key. Catalogue refreshes preserve dormant records. Reads and writes require an accessible listing and, for an episode, membership in its series cache. An account reset removes all progress.

Schema 15 adds nullable embedded audio and subtitle keys to the same checkpoint. Only numeric fingerprints, duplicate disambiguators and an explicit subtitle off value are stored. Legacy positions have no preference. Restart, completion, clearing the position and account reset discard these choices.

The playback repository should flush the previous item, call `begin(key)` once per tune, and keep the returned writer with that session. Pass `restart: true` to atomically clear an existing record before starting over. Save a `WatchProgress.resume(position, at)` checkpoint or finish with `WatchProgress.watched(at)`. The caller supplies its clock and decides when playback qualifies as complete. Close the writer after the final save. A later tune, completion, relock of the item or reset revokes the old writer. A stale save returns false. Manual `markWatched(key, at)` replaces a position with a watched marker. Supply null to clear the marker and the old position.

## Verification

Run `./tool/check.sh` for memory and temporary file contract tests, host consumers, boundary fixtures and the migration, reopen, publication failure and 20,000-channel checks. Mac CI also runs the SQLite suite and host tests. Minimum OS and device performance checks remain part of platform validation.

## Home queries

Schema 13 indexes recent titles and positive watch positions. Movies and series use a provider date (epoch seconds, epoch milliseconds or ISO date/time, with UTC for missing offsets). Missing or invalid dates fall back to the first successful local import of that typed ID. Older installations only have the last successful section timestamp, so migration uses that when available. Unknown publication times sort at the epoch. Ties use title and ID. A temporarily absent listing retains only its first import time in the date table. Reset clears it.

Both queries filter locks and the pending reset barrier before taking the requested number of rows. Recently added excludes hidden listings. A favourite can still be resumed from a hidden group. Unfinished episodes must exist in their parent series’ current cache. Cache replacement, checkpoints and watched edits invalidate the progress projection.

### Subtitle preferences

An additive migration creates `subtitle_choices` alongside the timing table.
The key combines the movie or individual series episode with a strong opaque
video fingerprint. Each row holds one SHA-256 file digest or NULL for explicit
Off. An absent row leaves the player default untouched. A nullable random
nonce links only an approved download to `subtitle_archive`, which retains
at most four nonce and HMAC proof pairs. A new confirmation uses a fresh
nonce. The choice and link change in one transaction. Revocation removes
the proof, so a stale copy of the separate archive cannot restore a file.
The database stores no subtitle bytes, service tokens, names, addresses,
paths or raw validators. Reads and writes
check current listing and episode access. Refresh preserves choices for stable
IDs, and account reset removes preferences and timing corrections together.
