# Guidecast product plan

Guidecast is a private IPTV player for one person who wants the same remote-friendly viewing experience at a desk and on a television. The first usable Mac release covers live TV, movies and series together. Android TV comes next, followed by Windows. Each installation works independently.

## Delivery order

| Milestone | Target | Exit condition |
| --- | --- | --- |
| 1 · Mac viewing experience | macOS 12+ on Intel x64 and Apple silicon, where supported by the OS | A private DMG passes setup, guide, on-demand, personalisation, privacy and performance checks on both architectures |
| 2 · Android TV | Android TV and Fire TV with Android 7.1 (API 25) or newer on 32-bit and 64-bit ARM | A sideloaded APK passes the same checks on real TV hardware with only a basic remote |
| 3 · Windows | Windows 10 and 11 x64 | A private installer passes the same checks with keyboard and mouse, including upgrade and display scaling |
| 4 · Later personalisation | All three platforms | Custom channel groups, local aliases and channel ordering preserve the original provider data and PIN restrictions |

Use [the story index](README.md#story-index) for build order and the live issue links for acceptance criteria and blockers. Start with [the design library and enforcement checks](https://github.com/kieranmchall/guidecast/issues/32) and build the [four replaceable infrastructure libraries](ARCHITECTURE.md#replaceable-infrastructure). Sign-in requires networking and the credential vault. Import requires sign-in and local storage. The player uses the shared origin policy and video slot. Live viewing requires both the catalogue and the player. Once setup works, import and navigation can progress independently. Prove live playback and the guide separately, then combine them in the preview. Develop movies and series against the same player. Integrate Home, search and access controls before the packaged release.

Start compatibility checks during the first Mac iteration. Prove that pinned Flutter, SQLite and player builds load on Intel macOS 12 and Android 7.1 ARMv7 TV hardware, exercise video beneath the Flutter overlay and test a D-pad on a small prototype. Recheck Windows x64 packaging early. These checks inform the shared implementation and do not require releasing the other apps first. If a target fails, isolate the failing dependency and test a compatible adapter or version. Record unverified combinations explicitly. Keep the agreed device range unless the owner changes it.

## The viewing experience

### 1. Get to Home

On first launch enter the provider base address, username and password. Accept an explicit port or path. Validate through the Xtream Player API, then import live groups and channels, film categories and listings, series categories and listings, and the provider guide. Show each section’s progress independently. A missing guide must never block video. Allow retry for incomplete sections.

On subsequent launches open Home from disk without playing anything. Keep Home, Live TV, Movies, Series, Search and Settings reachable in the same large-screen layout. Show favourite channels, films and shows, Continue Watching in last-played order, and recently added films and series. Prefer provider addition dates and fall back to the first local import time with title and ID as tie-breakers. Offer navigation even if all shelves are empty.

### 2. Watch live TV

The guide combines a group selector, channel names and logos, a horizontal programme timeline, now marker, preview and focused programme details. Open at the current time and last visible group. Navigate by time and channel while preserving the time anchor. Offer Today/Now. Empty listings remain tunable. Past and future selections show information only. There is no catch-up or scheduling.

| Action | Result |
| --- | --- |
| Move focus or hover | Update details while the current video and sound continue |
| Activate an untuned current programme or channel | Tune in the preview |
| Activate the tuned current programme or preview | Expand the same session to full screen |
| Back from full screen | Close a visible overlay first, then restore the guide, position and preview |
| Step channels in full screen | Move within the active visible group, skip restricted items and show now/next |
| Choose Previous channel | Toggle the two most recent successful tunes |
| Leave Live TV for another section | Release the stream and keep the last channel locally |

Allow one active stream per installation. Do not prefetch another channel’s media. Cancel superseded requests and ignore late callbacks. Full-screen transitions must preserve audio and position. Show connecting, buffering, retrying and failed states. Allow up to two automatic reconnects for transient errors, then Retry or Back. Authentication failures lead to account repair. Never repeatedly retry rejected credentials.

### 3. Browse on demand

Use category-based poster grids with text fallbacks. Film and series details show the provider’s available metadata. Load and persist film details and season/episode lists on demand. Preserve focus when returning. Search all local channel names, programme titles, movies and series, grouping by type. Selecting a match goes to the corresponding preview, guide slot or detail page.

Support pause, seek where possible, embedded audio and subtitle selection, and subtitles off. Save progress on pause, seek, stop, backgrounding and every 15 seconds while playing. Offer resume or restart for unfinished titles. Mark watched at natural end or 95% viewed and allow manual correction. Restart or mark unwatched clears the old position. At natural episode end show a ten-second countdown with Play now and Cancel. Continue across regular seasons, skip specials during automatic progression and stop at the final episode. A manual stop, relock or error cancels autoplay.

### 4. Make it personal

Favourite a channel, film or series without duplicating it. Hide and reorder provider groups separately by content type. Hidden groups leave normal navigation, while their items remain searchable and eligible for favourites. A lock takes priority over all other rules.

Use one local four-digit PIN. Keep locked group names visible with a lock. Suppress every protected title, logo, poster, programme, audio track, video frame and metadata shortcut wherever it could surface, including the OS media overlay and accessibility labels. For items belonging to multiple groups, all relevant locks must be open. Apply this both to data queries and immediately before playback. Unlock only the requested group. Relock manually, on process exit or after five minutes continuously in the background. Check elapsed time before painting on resume. Stop protected playback and clear exposed views when relocking.

Require the existing PIN for protection changes. Use a salted slow verifier protected by device storage and throttle repeated failures. Forgotten PIN offers only a confirmed full local reset, with an explicit list of what will be erased. Cancel leaves everything intact. Confirmation removes credentials, cached data, settings, artwork, restrictions and history, then returns to first launch. The PIN protects access through the app. It cannot prevent the device owner from deleting the installation.

### 5. Use the same controls everywhere

| Intent | TV remote | Desktop |
| --- | --- | --- |
| Navigate | D-pad | Arrows or pointer and scrolling |
| Activate | OK | Enter or single click |
| Dismiss or return | Back | Escape or visible Back |
| Change live channel in full screen | Up or Down with overlay closed | Up or Down or on-screen controls |
| Player actions, including previous channel | OK opens controls, navigate and select | Enter opens controls or click the action |
| Edit a group, favourite or PIN | Focus the visible action, then OK | Tab or arrows and Enter, or click |

Follow the [design system contract](DESIGN_SYSTEM.md) in every story. Use Material 3 inside the shared design library. All app-owned UI must reference its public components and semantic roles. The library owns standard margins and spacing, sizing, colours, typography, states and motion. No inline styling, magic numbers or hex colours.

Use predictable focus, explicit labels and a high-contrast outline. Avoid colour-only indicators and hover-only actions. Keep focused elements visible at larger text sizes. Back unwinds one layer at a time. Android Back at the root returns to the system. Stop playback on TV backgrounding and on system sleep. A desktop window losing focus alone need not stop an ordinary playing stream.

## Data and integration contract

Build an original Flutter app using [Clean Architecture, domain repositories and MVI](ARCHITECTURE.md). Share the interface, focus rules, provider adapter, database and playback state machine. Inject network, database, vault and player adapters in the host. Use Dio, SQLite, platform secure storage and an mpv-based engine such as media_kit initially. Keep OS lifecycle and packaging in the host. Replace the player adapter if hardware tests require it. Keep provider quirks out of widgets. The builder owns compatible package versions, schema details and cache limits within the agreed architectural boundaries.

### One account and one database

- Store the single provider login in macOS Keychain, Windows Credential Manager or Android Keystore-backed storage. Treat the extra guide URL as a secret. Keep credentials, tokenised artwork URLs, stream addresses and raw responses out of SQLite, logs, crash reports, screenshots, GitHub and build artifacts. Derive playback addresses in memory. Protect any necessary secret-bearing references separately.
- Prefer HTTPS and validate certificates. Warn that HTTP exposes credentials and content in transit, and obtain explicit consent for each insecure origin before sending requests. Declining sends nothing there. Never silently downgrade or forward credentials to an unrelated origin. Treat redirects and player subrequests as part of this rule.
- Correcting a password for the same normalised provider address and username preserves local preferences. Validate a replacement before discarding the current account. Switching identity, signing out or resetting requires a clear confirmation and clears the previous account’s local data. Require the PIN if enabled for ordinary account changes. Forgotten PIN recovery always resets everything.
- Use a versioned, per-installation SQLite database in app-private storage with transactional migrations. Keep one active catalogue. No hosted service, device pairing, cloud backup or second playlist. Preserve favourites, group order, locks and progress across valid refreshes and upgrades.

| Local records | Identity and behaviour |
| --- | --- |
| Provider groups, channels, movies, series and memberships | Key by type and provider ID within this installation. Preserve original order and many-to-many membership. Do not merge by name. |
| Seasons, episodes and movie details | Cache on demand. Key episodes by series and provider episode ID. Preserve the provider container and available metadata. |
| Guide sources, XMLTV channels and programmes | Namespace channel IDs by source. Index intervals by source, channel and UTC time. Query the visible window. |
| Assignments and clock corrections | Save manual choices by live channel ID, source and XMLTV channel ID. Keep adjustments separate from raw timestamps. |
| Favourites, group order, hidden and locked flags, last channel, watched state and resume points | Link to typed IDs independently of catalogue replacements. Retain dormant preferences for temporarily missing content. |
| Import runs, local search index and artwork cache | Track status per section. Rebuild derived indexes transactionally. Bound image storage and memory. |

### Xtream Codes and guide refresh

Use the provider’s Player API with the single account. Parse inconsistent string and numeric IDs, nullable fields, sparse categories and both keyed and list-shaped episode responses. Treat these as compatibility targets to verify against fixtures and an authorised provider.

| Purpose | Request convention |
| --- | --- |
| Account and server capabilities | player_api.php with credentials and no action |
| Live listings | get_live_categories and get_live_streams |
| Films | get_vod_categories, get_vod_streams and get_vod_info by vod_id |
| Shows | get_series_categories, get_series and get_series_info by series_id |
| Schedule | Provider xmltv.php plus one optional user-supplied XMLTV URL |
| Media | Provider live, movie and series paths using a channel, movie or episode ID and supported output format |

Refresh on setup, every 24 hours while running, on launch or return when overdue, and on demand. Coalesce concurrent requests. Import off the UI thread into staging tables. Verify payloads and atomically replace each successful section. Maintain last-success times. Keep the previous good data on errors, malformed or interrupted responses and unexpected empty replacements. Report the failed section and offer retry. A genuinely empty section at initial setup has an empty state. Cached browsing works offline. Playback still requires the provider.

Stream plain and gzip XMLTV. Honour explicit time offsets and otherwise use a known source or provider timezone, falling back to device local time with a visible indication. Save UTC instants. Match exact unambiguous EPG IDs, preferring the provider and then the extra feed for unmatched channels. Never guess between duplicate IDs. Use one source per row. Allow manual source and channel selection, search, preview and reset. Flag a vanished manual target. Removing the extra feed restores automatic matching for affected rows. Combine signed source and per-channel minute corrections once at display and lookup time, including now/next and daylight-saving boundaries.

## Release checks

Every story needs its stated evidence. Use synthetic catalogues, a controllable local Xtream simulator, generated schedules and authorised test videos. For an actual provider smoke test, enter secrets locally and record only redacted pass or fail results. Never commit real playlist data. Track actual device results separately from simulator coverage.

1. **First run and resilience.** Test valid, rejected and expired accounts, HTTP refusal, invalid certificates, unavailable servers, malformed fields, partial imports, interrupted refresh, identity replacement, offline relaunch and upgrade. Check secrets never appear in persisted diagnostics.
2. **Guide and playback.** Exercise HLS and MPEG-TS live feeds, MP4 and MKV on demand, H.264 at 1080p and HEVC 4K where the hardware decoder supports it. Verify sound, track changes, 30 minutes of stable playback and repeated channel switching. On a controlled local 1080p feed with a one-second keyframe interval, target first picture within three seconds for 95% of 20 tunes. Report provider latency separately.
3. **Library scale.** Use 20,000 channels, 100,000 movies, 20,000 series and 1,000,000 guide entries. These are test counts, not import caps. In release mode with a populated database, target interactive Home within three seconds of process start on desktop and five seconds on TV over five runs. Across 100 actions target 95th-percentile input-to-focus paint under 100 ms and first local search results within 500 ms of the final keystroke. Repeat while refreshing and playing. Report memory, device, OS, architecture, app version and any missed targets.
4. **Interaction and privacy.** Record player and focus transitions before each action. Verify one stream through preview/full screen, no tune on hover, keyboard-only access, remote-only setup, cancellation during countdown and suppression of restricted items after relock. Exercise overlapping groups, repeated failures, reset cancellation and full reset.
5. **Design consistency.** Pass the [mandatory design checks](DESIGN_SYSTEM.md#required-checks) and review component and screen snapshots for desktop and TV. Confirm the host and feature packages contain no independent visual styling.
6. **Infrastructure.** Run the four [contract suites](ARCHITECTURE.md#replaceable-infrastructure) with test and production bindings. Verify platform secure storage and native media transport on each target.
7. **Distribution.** Build private versioned GitHub Releases with checksums and accurate signing and installation instructions. Test clean install and upgrade on each target class, including minimum OS versions and physical TV remotes. Keep signing keys outside Git. A passing build alone is insufficient evidence of playback. Record gaps before claiming support.

The timing thresholds, checkpoint interval, completion percentage and retry count are initial engineering targets. Measure them on named hardware and document any proposed revision with evidence. Do not mask failures with longer waits.

## Boundaries and references

Outside these releases are multi-playlist support, profiles, content provision, recording, live pause or rewind, catch-up, multi-view, offline downloads and store publication. Custom groups and channel edits belong to milestone 4. Cross-device sync remains a future decision. If revisited, evaluate [Google Drive app data](https://developers.google.com/workspace/drive/api/guides/appdata) and [TV device authorisation](https://developers.google.com/identity/protocols/oauth2/limited-input-device) for favourites, group preferences and progress. No sync provider or JSON format is committed.

Use the [archived Xtream Player API reference](https://github.com/engenex/xtream-codes-api-v2), an [independent JavaScript client](https://github.com/brunocarvalhodearaujo/xtream-codes/blob/master/src/Player.js) and [Patina’s Xtream adapter](https://github.com/teng-lin/patina-iptv/blob/HEAD/crates/iptv-providers/src/xtream/mod.rs) to compare protocol behaviour. TiviMate informs navigation. No Smarters source release is assumed and no player source or branding is imported.

Check [Flutter platform support](https://docs.flutter.dev/reference/supported-platforms), [media_kit](https://pub.dev/packages/media_kit) and [Android TV navigation guidance](https://developer.android.com/training/tv/get-started/navigation) when choosing the initial versions. Flutter is phasing out Intel Mac support, so pin and test the complete build chain.

## Open decisions for the planned releases

None. Hardware results and provider compatibility are validation work. Future sync design is outside these milestones.
