# Catalogue import

After sign-in the host opens the app-private SQLite file for the restored login. Settings reports the status of each section. Open Live TV, Movies or Series to browse a page, retry that section or see a valid empty result. Selecting a title explains the connection requirement. Streaming belongs to the playback stories.

In **Settings → Library and navigation**, each section shows its last successful publication in UTC. Choose **Refresh library** to request all three sections immediately or use a section’s retry button when offered. Older builds could show LI101 for either provider rejection or inaccessible storage. Current imports identify saved login access separately. You can leave Settings during a refresh and return to check progress. Launch and resume check the 24-hour deadline per section. A session timer handles the next deadline while the app stays open. Missing sections and older databases with unknown timestamps are due immediately. A failed scheduled attempt waits a day before the next timer retry. Returning to the app or explicitly retrying can check sooner.

The session queues one writer at a time and combines overlapping requests for the same work. A targeted retry can revisit a failed section while another finishes. If a previously populated list of groups or titles comes back empty, keep the saved section. An interrupted stream, malformed record or failed transaction also leaves the saved listings and date in place. A complete nonempty provider response can remove titles. The provider supplies no independent expected count, so a well-formed shorter response is treated as an updated catalogue.

The data adapter reads the saved login from the vault and uses the active origin policy for the six Xtream category and listing actions. Response arrays are framed and decoded in a worker isolate in bounded chunks. A record over 1 MiB fails the section. The repository stages up to 500 validated records per database call and waits for acknowledgement from the SQLite writer isolate between batches. Only a complete pair of arrays publishes. Observers read local pages after commit. No credentials, request addresses, media URLs or response bodies enter presentation state.

Each identity combines the family and provider key. Decimal strings normalise to the corresponding integer spelling. Opaque keys retain their case. Repeated names, group memberships and provider order survive import. Only public static image references are retained. No images are fetched. An absent image or optional field is valid.

For display names, the importer turns a spaced ` // ` separator into ` / `. It prefers a safe `name`, then a safe `title`. If a supplied label is blank, too long or contains sensitive text, the importer can keep the row as `Listing <id>`. A missing name and title, or a standalone address without a safe alternative, still fails the section.

## First library download

When no section has been published, the signed-in session shows the progress
of Live TV, Movies and Series. First sign-in requires both provider validation
and a successful secure save. Reopening the app can restore that login offline.
“Signed in on this device” describes the local session. A later catalogue
request may still be refused. Back or **Open Home** lets the viewer browse
while the download continues. A previously published section, including a
valid empty one, takes the viewer straight to Home on restart.

**Retry download** requests just the failed sections through the same session.
Each attempt reads the saved login again. A failed refresh leaves any previous
publication in place. If every first response contains valid empty arrays,
the screen reports an empty library. An interrupted, malformed or refused
request cannot produce that result.

The host opts into typed import diagnostics. The first digit after LI gives
the stage. The last two digits identify the cause. Quote only the code when
asking for help.

| Prefix | Stage | Example |
| --- | --- | --- |
| LI2 | Open or prepare local storage | LI231 means the writer was busy |
| LI3 | Read saved login | LI303 means secure access was denied |
| LI4 | Download groups | LI411 means the provider refused access |
| LI5 | Download listings | LI523 means the connection was interrupted |
| LI6 | Publish the section | LI615 means an empty update would replace saved data |
| LI7 | Read published listings | LI732 means local storage was unavailable |

The [first-import fixture](../../../apps/guidecast/test/first_import_test.dart)
uses a synthetic account, fake secure storage and scripted transport. It
checks an offline SQLite restart separately from the desktop and TV remote
flows. To capture the latter, set `GUIDECAST_EVIDENCE` to a private directory
when running the fixture with Flutter. Only post-sign-in screens are captured.

## Poster diagnostics

Home, Search and group libraries use the same poster loader. Posters and thumbnails can follow up to two safe image redirects. Focus a placeholder to see a failed request’s code. An absent reference keeps a quiet placeholder. For a rejected reference the importer saves only a fixed reason, so focus can explain it even after restart. Neither case sends a request. A library refresh can replace an outdated reference. It cannot make a blocked destination safe.

The prefix identifies the original poster (`AR1`), a thumbnail (`AR2`) or the original after a missing thumbnail (`AR3`). Before the split below, `AR104` could also indicate a malformed address or any of several safety checks on the original. That code alone cannot identify the cause on an older installation.

| Original poster | Meaning |
| --- | --- |
| AR102 | Image download exceeds 512 KiB |
| AR104 | Safety refusal with no more specific reason |
| AR119 | Invalid image link |
| AR120 | Link may contain private data |
| AR121 | Origin policy refused the source |
| AR122 | Redirect blocked |
| AR123 | At least one network address failed the public address check |
| AR124 | Address lookup returned no results |
| AR125 | Redirect loop |
| AR126 | Redirect limit exceeded |
| AR127 | Redirect would downgrade HTTPS to HTTP |
| AR128 | Missing or ambiguous redirect destination |
| AR129 | Invalid numeric address |
| AR130 | Non-public literal address |
| AR131 | External image port blocked |
| AR132 | Provider origin mismatch |
| AR133 | Invalid numeric redirect address |
| AR134 | Non-public redirect literal |
| AR135 | External redirect port blocked |
| AR136 | Redirect conflicts with provider approval |
| AR137 | Image link rejected at import |
| AR138 | Possible private data in an imported link |
| AR139 | Unsupported content such as video or executable data |
| AR140 | Animation or multiple frames |
| AR141 | Width or height exceeds 4096 pixels |
| AR142 | Image exceeds eight million pixels in total |
| AR143 | Image service signalled a rate or bandwidth limit or requested a delay |

Older builds reported all three size limits as `AR102` on a saved poster. That code alone cannot tell which limit the image hit. The previous thumbnail rule applied only to exact TMDB `original` paths with certain suffixes. A saved width such as `w780` went straight to the full download. Resizing for the card happens after both the transfer and source size checks.

For existing and freshly imported movies and series, the loader now recognises TMDB `original`, `w780`, `w1280` and `w600_and_h900_bestv2` poster paths and asks for the same key at `w500`. A missing rendition can fall back to the saved link. A saved `w500` is used directly. If the file or source dimensions exceed a limit, the loader tries `w342` once. A missing smaller image retains the size explanation. Denial, backoff, invalid data and safety failures stop recovery. All requests remain anonymous and individually checked. Other sources use their saved link unchanged.

The app checks the image descriptor before decoding a frame. The renderer checks the dimensions again. The queue still runs at most eight loads with a 32-image cache. A separate cache remembers up to 256 size failures, smaller-width selections or terminal recovery failures without storing more image bytes. Changes to groups or the catalogue, reset and session disposal clear both caches. If no usable rendition fits, ask the provider for smaller artwork. Refreshing the same link cannot change the limits.

Movie and series posters allow encoded spaces (%20) within a name. No other escape is accepted. Saved references keep that spelling through the anonymous request, thumbnail fallback and safe redirects. A normal library refresh can recover older discarded artwork. Live logos keep their existing rules.

The new .jpgv, .jpe and .jfif suffixes are candidates for an image request. The app checks the body regardless of the suffix or MIME type. It also supports .bmp with a 40-byte Windows header and uncompressed 24-bit RGB pixels. JPEG, PNG, GIF, WebP and AVIF still require a supported static decoder on the platform. The reader enforces 512 KiB, 4096 pixels per side and eight million source pixels. The decoder must provide one frame fitted within 320 × 480. The [synthetic import fixture](../../../apps/guidecast/test/poster_import_test.dart) exercises generated images, movie and series refresh, SQLite reopen, unsafe destinations, misleading headers and focus on both layouts.

A missing image response (AR101), failed download (AR106), TLS failure (AR109) and decoding error (AR105) retain separate codes. Quote only the code when asking for help.

## Verification

Run `./tool/check.sh` on the pinned Linux SDK. The [host fixture](../../../apps/guidecast/test/catalogue_test.dart) uses identical repository and application code on the memory fake and SQLite. It fails movies, retries only that section and reopens the SQLite file offline. The [desktop and TV captures](../../../apps/guidecast/test/goldens) cover mixed results, focused listings and dismissal of the playback notice. Regenerate intentional changes in apps/guidecast with `flutter test test/library_test.dart --update-goldens` on pinned Linux. Both CI systems exercise keyboard and simulated remote input. Hardware and release-mode performance remain separate checks.

The [refresh fixture](../../../apps/guidecast/test/refresh_test.dart) runs interrupted, duplicate and empty responses against both storage adapters while a scripted player stays active. The scheduler suite uses a controlled clock. The SQLite suite also injects a late transaction failure and upgrades an existing library. The playback simulation verifies session continuity only.
