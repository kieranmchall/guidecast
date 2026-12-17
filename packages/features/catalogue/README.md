# Catalogue import

After sign-in the host opens the app-private SQLite file for the restored login. Home reports the status of each section. Open Live TV, Movies or Series to browse a page, retry that section or see a valid empty result. Selecting a title explains the connection requirement. Streaming belongs to the playback stories.

Home shows each section’s last successful publication in UTC. Choose **Refresh library** to request all three sections immediately. Launch and resume check the 24-hour deadline per section. A session timer handles the next deadline while the app stays open. Missing sections and older databases with unknown timestamps are due immediately. A failed scheduled attempt waits a day before the next timer retry. Returning to the app or explicitly retrying can check sooner.

The session queues one writer at a time and combines overlapping requests for the same work. A targeted retry can revisit a failed section while another finishes. If a previously populated list of groups or titles comes back empty, keep the saved section. An interrupted stream, malformed record or failed transaction also leaves the saved listings and date in place. A complete nonempty provider response can remove titles. The provider supplies no independent expected count, so a well-formed shorter response is treated as an updated catalogue.

The data adapter reads the saved login from the vault and uses the active origin policy for the six Xtream category and listing actions. Response arrays are framed and decoded in a worker isolate in bounded chunks. A record over 1 MiB fails the section. The repository stages up to 500 validated records per database call and waits for acknowledgement from the SQLite writer isolate between batches. Only a complete pair of arrays publishes. Observers read local pages after commit. No credentials, request addresses, media URLs or response bodies enter presentation state.

Each identity combines the family and provider key. Decimal strings normalise to the corresponding integer spelling. Opaque keys retain their case. Repeated names, group memberships and provider order survive import. Only public static image references are retained. No images are fetched. An absent image or optional field is valid.

For display names, the importer turns a spaced ` // ` separator into ` / `. It prefers a safe `name`, then a safe `title`. If a supplied label is blank, too long or contains sensitive text, the importer can keep the row as `Listing <id>`. A missing name and title, or a standalone address without a safe alternative, still fails the section.

## Verification

Run `./tool/check.sh` on the pinned Linux SDK. The [host fixture](../../../apps/guidecast/test/catalogue_test.dart) uses identical repository and application code on the memory fake and SQLite. It fails movies, retries only that section and reopens the SQLite file offline. The [desktop and TV captures](../../../apps/guidecast/test/goldens) cover mixed results, focused listings and dismissal of the playback notice. Regenerate intentional changes in apps/guidecast with `flutter test test/library_test.dart --update-goldens` on pinned Linux. Both CI systems exercise keyboard and simulated remote input. Hardware and release-mode performance remain separate checks.

The [refresh fixture](../../../apps/guidecast/test/refresh_test.dart) runs interrupted, duplicate and empty responses against both storage adapters while a scripted player stays active. The scheduler suite uses a controlled clock. The SQLite suite also injects a late transaction failure and upgrades an existing library. The playback simulation verifies session continuity only.
