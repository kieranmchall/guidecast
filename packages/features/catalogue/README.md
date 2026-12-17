# Catalogue import

After sign-in the host opens the app-private SQLite file for the restored login. Home reports the status of each section. Open Live TV, Movies or Series to browse a page, retry that section or see a valid empty result. Selecting a title explains the connection requirement. Streaming belongs to the playback stories.

The application requests only missing sections. The data adapter reads the saved login from the vault and uses the active origin policy for the six Xtream category and listing actions. Response arrays are framed and decoded in a worker isolate in bounded chunks. A record over 1 MiB fails the section. The repository stages up to 500 validated records per database call and waits for acknowledgement from the SQLite writer isolate between batches. Only a complete pair of arrays publishes. Observers read local pages after commit. No credentials, request addresses, media URLs or response bodies enter presentation state.

Each identity combines the family and provider key. Decimal strings normalise to the corresponding integer spelling. Opaque keys retain their case. Repeated names, group memberships and provider order survive import. Only public static image references are retained. No images are fetched. An absent image or optional field is valid.

## Verification

Run `./tool/check.sh` on the pinned Linux SDK. The [host fixture](../../../apps/guidecast/test/catalogue_test.dart) uses identical repository and application code on the memory fake and SQLite. It fails movies, retries only that section and reopens the SQLite file offline. The [desktop and TV captures](../../../apps/guidecast/test/goldens) cover mixed results, focused listings and dismissal of the playback notice. Regenerate intentional changes in apps/guidecast with `flutter test test/library_test.dart --update-goldens` on pinned Linux. Both CI systems exercise keyboard and simulated remote input. Hardware and release-mode performance remain separate checks.
