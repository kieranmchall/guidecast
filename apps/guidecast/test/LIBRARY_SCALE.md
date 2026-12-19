# Library scale

Run these checks explicitly on the [plan's synthetic dataset](../../../PLAN.md).
Use the pinned SDK in a disposable checkout. Keep the database and media in a
private temporary directory. The fixture generates all names, times and IDs.
It uses the normal import workers, publishes 100 groups per section, and
changes the titles while keeping IDs stable on refresh.

## Storage and use cases

From the repository root with locked dependencies installed, run

```sh
unset XTREAM_BASE_URL XTREAM_USERNAME XTREAM_PASSWORD
dart build cli --target=apps/guidecast/test/library_scale_benchmark.dart --output=build/scale
bench="$PWD/build/scale/bundle/bin/library_scale_benchmark"
"$bench"
(cd packages/shared/database/database_sqlite && dart test test/search_plan_test.dart)
```

The AOT command creates and deletes a temporary file, checks published counts
and final pages, then reads all 20,000 station windows individually with room
for one excess slot. It checks all counts again after refresh. Each series of
100 searches mixes distributed programme matches, the last movie, the second
page of a common term, an absent term and the last channel. The clock includes
the search isolate, page materialisation and access rechecks. An invalidated
snapshot costs time even if the result has to be discarded and read again.
Only inputs dispatched before publication completes count toward the
concurrent subset. Percentiles use nearest rank.

For individual storage samples, run `"$bench" --search-samples`. This adds
a third series of 100 searches after the refresh finishes, before verifying
all station windows. Every returned title must carry the refreshed suffix.
The benchmark prints one numeric row per search after each series.
Each row gives the one-based ordinal, start time relative to the series,
one duration per read attempt (including any stale reads), and time to
validate the page and recheck access.
Each attempt has a separate numeric snapshot row with the same ordinal,
attempt number and nine timestamps relative to the series start. The VM's
monotonic clock spans both isolates. The timestamps mark the start of the
adapter read, dispatch, worker entry, read-only connection open, setup
complete, query complete, read transaction ended, connection closed and
caller receipt. The check rejects missing or reordered rows and any mark
outside its attempt.
All times are in microseconds. The refresh series also records start and
finish times around each publication in fixture order. The Windows check
validates all three series against the aggregates and reports each input over
500,000 microseconds before rounding. The default and seed commands keep
their original output.

The four `Writer` rows follow fixture publication order (live, movies,
series, guide). They time SQLite `COMMIT`, the wait for existing searches
to close, a passive checkpoint attempt and writer close. On the pinned
engine each background writer defers its automatic checkpoint until after
commit. The verifier requires the drain and passive intervals for both the
movie and guide replacements. Smaller writes may omit both intervals.

When the WAL reaches the connection's threshold the owner announces the
commit before the checkpoint. Searches already in flight close their
snapshots and discard the result. They may retry against the committed
WAL while the writer copies pages. The writer waits up to 500 ms for those
searches, attempts PASSIVE even on expiry and closes before `finish` returns.
Later searches can still overlap I/O. All retries and access checks count.

The Windows standard run reported a failed refresh page check without
identifying which condition failed. A [two-connection test](library_scale_search_test.dart)
reproduces one possible cause. A writer can commit after the search returns
an immutable page but before its owner receives the change notification.
The live access check then rejects the old title.

The refresh clock includes reading the relevant publication times before
each attempt. A denied page can be discarded only if the corresponding
committed time changed from the seed to the refresh and every replacement
passes access with the exact fixture suffix change, IDs and programme slots.
Before considering a retry the check verifies each expected ID, title,
channel, slot, position and continuation against the synthetic query.
Programme titles and channel names have separate publications. The benchmark
waits for any outstanding publication acknowledgement in this case to avoid
counting the same change twice. The rejected page, checks and wait count in
the same input, with the original four-invalidation cap for the whole series.
The report distinguishes malformed pages (`check-searchMalformed`), old
post-refresh titles (`check-searchPostRefreshTitle`), denied access without
a matching publication (`check-searchAccessDenied`) and an inaccessible or
mismatched replacement (`check-searchReplacementRejected`). All four fail
the check. The parser also recognises the original `check-searchPage` code.

The verifier enforces ordered marks inside each publication. For a slow
refresh input, `Writer overlap` gives each nonzero intersection of a writer
stage with that attempt's reader close and post-reply time. These intervals
overlap the original measurements and must not be added to them. Coincident
work alone cannot identify a lock or prove a checkpoint succeeded.

### Windows comparison on all 300 inputs

The Windows runner uses three fresh disposable databases and three
invocations of the same AOT binary, each with its own five-minute budget.

1. `--search-samples` opens and closes a reader for every request.
2. `--cached-search-samples` measures the original pre-opened control.
3. `--windows-search-samples` uses the [Windows host factory](../lib/windows_search.dart)
   and one signed-in search source. Its first input includes opening the
   worker and connection in the dispatch time. The verifier requires a
   separate `Windows reader shutdown_us` measurement after the final page.

Compare baseline, refresh and post-refresh separately across the three
runs, including every miss, retry, overlap count and peak RSS. Scheduling
and file cache state can differ between runs. None includes paint.

The second and third runs each reuse one isolate and one read-only connection
across all three series. Each requests a 16 MiB SQLite page cache and checks the setting
before accepting requests. This is a suggested cache size. It places no
limit on total process memory. Each request uses the existing search SQL,
publication coordination, access checks and stale snapshot handling.
Concurrent requests are refused. A fresh transaction holds any current
grants in an in-memory temporary table. Rollback and an empty-table check
precede delivery, including on a failed query. No read transaction spans
two requests. No writer, checkpoint, or durability setting changes.

The cached report records zero per-request open and close time. The
`Cached reader` line reports setup and awaited shutdown separately in
microseconds, and the actual number of requests, including retries. The
verifier rejects any mismatch with the full set of samples. Shutdown stops
new requests, discards outstanding replies and waits for the isolate to
close its handle before the benchmark verifies the final snapshot and
removes the file. The Windows host uses the same read transactions without
a timing callback. Other hosts keep opening a fresh reader per search.

### Windows connection cleanup comparison

After all three 300-input trials, `windows_library_scale.dart` builds and runs
a separate [AOT probe](../../../packages/shared/database/database_sqlite/test/close_comparison.dart).
It replaces 100,000 synthetic movies in a fresh database through the normal
background writer. Four independent readers run from the start of publication
until it finishes, at most 512 attempts each, with 25 ms between attempts.

* **search** uses the normal timed search, including the temporary grants
  table and title folding callback. Discarded snapshots remain in the sample.
* **file** opens the same database read-only and looks up a known ID without
  registering a Dart callback.
* **memory** exercises the same folding callback in a private in-memory
  database without opening the published file.
* **persistent** opens a read-only connection in a dedicated isolate before
  publication. It checks the old title, ends that read, and signals readiness.
  Each timed lookup runs the same ID query as **file** in a fresh transaction.
  No transaction stays open between requests. After publication and all
  in-flight reads finish, the same handle must see the new title before close.

For the first three readers the verifier checks ordered worker entry, open, setup,
query, transaction end and close timestamps. It reports the number of closes
that began before publication finished, maximum transaction end and close
durations, and the publication-relative start of the longest close. All
values are microseconds. Every close over 500,000 microseconds gets its own
line. The readers have different workloads. This diagnostic measures overlap
and cannot identify the cause of a stall on its own. It leaves the original
search latency target and checks unchanged.

The two file controls also report **Transaction** time from the call to
`BEGIN` through return from `END`. This excludes opening, setting query-only
mode, closing and dispatch. It includes query preparation and result checking.
`started_before_publish` on this line counts transactions that began before
publication finished. A slow file open may leave no such transaction even
when the worker started in time. Compare peaks and overlap counts separately.
The persistent connection also reuses its isolate and SQLite cache, so the
comparison cannot attribute a difference solely to connection lifetime.

For each reader the **Stage** lines alone sum to the publication duration
in `during_us`. The first three readers have eight stages covering the wait for the
first worker, open, setup, query, transaction end, close, gaps from close
to the next worker entry and the tail after the last close. A gap includes
the planned 25 ms delay, delivery to the caller and scheduling. It cannot
be attributed solely to SQLite.

For **persistent**, the six stages cover time to the first `BEGIN`, the
`BEGIN` call, query, `END`, gaps between transactions and the remaining
tail. Its one open and close sit outside the publication window. The **file**
setup stage still includes `BEGIN`. Transaction totals overlap these stages
and must be kept out of the stage sum.

Each `max_us` is the full longest interval for that stage, even if it ran
past publication. `peak_start_us` locates it relative to publication start.
A missing gap or tail reports zero. Compare roles separately because they
run concurrently. Their totals must never be added together.

### Windows search on a pre-opened connection

The probe then creates a second disposable file and publishes another
100,000-movie replacement. The last movie belongs to a protected group.
Two readers search for that movie with a one-row limit per section. The
same 25 ms delay and 512-attempt cap apply to each reader independently.

* **fresh** calls the normal adapter search with an unlocked group. Each
  attempt opens and closes its own read-only connection. The probe retains
  invalidated attempts. After publication it relocks the group during a real
  search, requires the outstanding page to be discarded and checks that the
  next page excludes the movie.
* **warm** owns one pre-opened read-only connection on one isolate. It runs
  the adapter's [visibility, title and programme SQL](../../../packages/shared/database/database_sqlite/lib/src/guide_queries.dart)
  across all four sections. Only the movie section has fixture data. Setup
  starts a transaction, installs the synthetic grant in a memory-only temp
  table and enables query-only mode before reading. Release rolls back that
  transaction and verifies the grant table is empty. Before and after the
  publication, the same handle must hide the movie without the grant, find
  the correct title with it and hide it again after both success and a
  simulated failure. Only timings return to the caller.

Each **Worker** line measures the whole attempt on that isolate, including
the fresh connection's open and close or the warm reader's setup and release.
The warm reader opens before the trial and closes after all requests finish.
The harness awaits its shutdown before deleting the database. Worker times
exclude dispatch, caller-side validation and paint. The warm worker checks
rows locally and never delivers results to the app. It also reuses the
isolate, callback and cache. Use this trial to locate delays, and keep the
500 ms target on the original 300 searches.

#### Locating the wait

Each **Query** line describes one part of the warm reader's **Stage query**.
The probe checks visibility first, then channels, programmes, movies and
series in the original trial order. Each statement has three phases.

* **prepare** includes argument construction and statement preparation.
* **select** binds parameters, executes the statement and materialises rows.
* **finish** closes the statement and validates the result locally.

These 15 intervals use the same monotonic clock as the fresh reader. Equal
adjacent timestamps are valid. The verifier requires each warm row to have
18 ordered timestamps, with up to nine decimal digits per timestamp. It
reconciles the sum of the 15 `during_us` values with the query stage.
Setup and grant release stay outside that sum.

For each phase, `fresh_close_us` counts time shared with **all** fresh
connection closes in that publication. `max_us` and `peak_start_us` locate
the longest instance of that phase. `peak_fresh_close_us` counts its overlap.
Different phases may peak on different attempts. To reconstruct one actual
slow request, read `longest_query_us` and `longest_query_fresh_close_us`
across the 15 lines. Those durations and overlaps refer to the phase within
the same longest query, choosing the first in a tie. All overlap values stop
at publication completion even when the query and close continue. Concurrent
time alone cannot identify a lock or distinguish I/O from scheduling.

#### Read-only page cache comparison

A third disposable publication repeats the protected trial with a fresh
adapter reader (**fresh16**) and a pre-opened reader (**warm16**). Only
the latter requests a 16 MiB main database page cache. SQLite reports the
setting in `warm_cache_kib` for both protected trials. The verifier requires
a smaller positive default in the first trial and 16,384 KiB in the second.
This is a suggested page cache size, not measured memory use. No writer,
checkpoint or durability setting changes. Both trials perform the same
old and new title checks, abort, rollback and relock checks.

The larger cache tests whether retaining more pages across repeated title
scans reduces time spent reading the file. Compare the same query phases
and their fresh close overlap separately in each trial. A fast trial without
a comparable long close provides little evidence about the original stall.
Each trial has its own publication clock and CPU and storage contention can
vary between trials. Neither trial changes the 300-input benchmark.

### Windows search lifetime

The Windows host reserves a single SQLite search session at library open.
It starts the worker only on the first read. Each request takes fresh grants
and reads the current publication. Relocks and publications invalidate
in-flight pages. The adapter refuses a second owner or overlapping read.

`StoredSearch.retire()` immediately blocks new work and selections, drains
the running request, discards queued results and joins the worker. The
signed-in library waits for retirement before erasing storage or closing
the writable handle. SQLite rejects synchronous reset or close while a
reader is reserved. A failed reader release during reset preserves the
pending marker and leaves the library locked for retry.

The [SQLite tests](../../../packages/shared/database/database_sqlite/test/search_session_test.dart)
exercise revocation, publication, worker failure, exclusive ownership and
file replacement without timing hooks. The [Windows host tests](windows_viewing_test.dart)
unmount the library during a real read with and without reset, then verify
that the sidecars disappear and the renamed file reopens.

### Cloud storage sample

Guidecast `e1518963548043b075ffcb8f94cbb496662400fd` has no declared
version in the app pubspec. The host ran Flutter 3.50.3 and Dart 3.14.3
on Debian 13, Linux 6.18.64 x86-64, AMD EPYC 9V74, four shared CPU cores
of quota and a 16 GiB memory limit. SQLite ran on tmpfs, excluding physical
disk latency. Both snapshots contained 20,000 channels, 100,000 movies,
20,000 series and 1,000,000 slots. Independent SQLite counts agreed.
This baseline predates the fixture guard, grouped page optimisation and
stricter raster and playback probes. Do not count it as validation of the
new continuity assertions.

The shared host was busy during this AOT run. Import took 16.576 s and
refresh took 22.039 s. The seeded file occupied 176,934,912 bytes. Peak
process RSS was 68,915,200 bytes, excluding tmpfs.

| Operation | Samples | Median ms | p95 ms | Max ms |
| --- | ---: | ---: | ---: | ---: |
| Reopen database and read Home shelves | 5 | 3.81 | 5.63 | 5.63 |
| Two-hour station window | 100 | 0.34 | 3.15 | 6.79 |
| Search page | 100 | 234.42 | 434.22 | 655.67 |
| Station window in refresh series | 100 | 0.31 | 0.65 | 3.76 |
| Search page in refresh series, four retries included | 100 | 203.52 | 518.51 | 689.42 |
| Search begun before refresh completed | 92 | 217.53 | 554.32 | 689.42 |

A lower-contention pilot using the same SQLite adapter before the fixture
clock correction measured 210.96 ms search p95 and 263.03 ms during refresh
(100 queries each). This variation matters when interpreting the 500 ms
target. These measurements exclude paint.

### Query plans

The plan test runs `EXPLAIN QUERY PLAN` against the actual adapter statements
after a v13 upgrade. The earlier plan could scan all programme rows per live
channel. On the full fixture a pilot query was still running after 62 seconds.

| Query | Relevant plan steps with SQLite v14 schema |
| --- | --- |
| Grouped page and count | `by_group (kind=? AND group_id=?)`, then per-listing joins. The page sorts provider order keys before loading metadata. |
| Listing substring | `SEARCH c USING INDEX sqlite_autoindex_channels_1 (kind=?)` in provider order, then page |
| Programme candidates | `SEARCH z USING PRIMARY KEY (channel=?)`, `station_sources (channel=?)` |
| Programme matches | `by_interval (source=? AND channel=?)`, duplicate guard on `(source,channel,start)` |
| Visible windows | `by_interval (source=? AND channel=? AND start<?)`, `mapped_stations (source=? AND station=?)` |

Search supports arbitrary substrings. Rare terms can still visit all titles
in a section. Each station has folded title blocks of up to 128 entries to
reject misses before reading its slots. The final per-title comparison,
source precedence, access and duplicate checks all happen before paging.
The projection adds storage and one streaming pass at upgrade or publication.
Reset, extra-guide removal and failed publications cover it transactionally.

The `guide_search` table uses SQLite index pages. With a default 4096-byte
page, payloads above 1002 bytes spill onto overflow pages. In the synthetic
fixture the refresh suffix expands each station's 50 folded titles from
849–850 to 1049–1050 UTF-8 bytes. Keeping them together added 20,000
overflow pages. The index builder now budgets for the folded text, newline
separators, key and record header. The refreshed fixture fits in 40,000
blocks with no overflow pages, checked with SQLite `dbstat` on Linux.
A single long title stays intact. When a key alone would occupy over half
the budget, a page-sized text limit avoids repeating the key for every
short title. Both cases may still use overflow pages. Existing installations
pick up the new layout on the next successful guide refresh for each
source. The stored format and query are unchanged.

## Signed-in app in release mode

Use a Linux x86-64 Flutter SDK with release artifacts, GTK 3, OpenGL ES 2, a
display, a C compiler, mpv and FFmpeg with x264. Set `FLUTTER_ROOT` to the
pinned SDK. From the same shell build the test entrypoint, with its own GTK
window and the real signed-in library, SQLite adapter and mpv surface.

```sh
set -eu
umask 077
work=$(mktemp -d)
mkdir "$work/media" "$work/data" "$work/lib"
(cd apps/guidecast && flutter assemble --no-version-check --output=build/out \
  -dTargetPlatform=linux-x64 -dBuildMode=release -dTargetFile=test/library_scale_release.dart \
  -dTreeShakeIcons=false -dDartObfuscation=false -dTrackWidgetCreation=false \
  release_bundle_linux-x64_assets)
out="$PWD/apps/guidecast/build/out"
engine="$FLUTTER_ROOT/bin/cache/artifacts/engine"
ln -s "$out/flutter_assets" "$work/data/flutter_assets"
ln -s "$engine/linux-x64/icudtl.dat" "$work/data/icudtl.dat"
ln -s "$engine/linux-x64-release/libflutter_linux_gtk.so" "$work/lib/"
ln -s "$out/lib/libapp.so" "$out"/native_assets/linux/*.so "$work/lib/"
cc apps/guidecast/test/library_scale_linux.c -o "$work/app" \
  -L"$work/lib" -lflutter_linux_gtk -l:libgtk-3.so.0
cd "$work"
"$bench" --seed
ffmpeg -v error -nostdin -f lavfi -i testsrc2=size=320x180:rate=25 \
  -f lavfi -i sine=frequency=440:sample_rate=48000 -t 180 -c:v libx264 \
  -threads 2 -preset ultrafast -b:v 560k -g 50 -sc_threshold 0 -c:a aac \
  -b:a 64k -f hls -hls_time 2 -hls_list_size 0 -hls_segment_filename media/p%d.ts media/index.m3u8
export LD_LIBRARY_PATH="$work/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
run_scale() (
  if [ "$3" = 1 ]; then
    cd "$(mktemp -d "$work/play.XXXXXXXX")"
    cp "$work/guidecast-scale.synthetic.sqlite" "$work/guidecast-scale.synthetic.sqlite.ready" .
    ln -s "$work/media" media
  fi
  BENCH_FIXTURE=synthetic-only BENCH_START=$(date +%s%6N) BENCH_TV="$1" BENCH_ACTIONS="$2" \
    BENCH_LIVE="$3" BENCH_QUERY="$4" "$work/app"
)
for layout in 0 1; do
  for pass in 1 2 3 4 5; do run_scale "$layout" 0 0 no; done
  run_scale "$layout" 100 0 yes
  run_scale "$layout" 100 1 no
  run_scale "$layout" 0 1 yes
done
```

Seeding refuses to replace existing files. Launch requires explicit fixture
opt-in, a completed seed marker and a regular synthetic database. Keep the
actual database and its sidecars in the working directory. Symlinks to
them are rejected. Delete the private temporary directory after collecting
the numeric summaries.
Use a filesystem allowing executable files for `work`. To isolate storage on
tmpfs, put the fixture and media there and launch the executable from its
original directory by absolute path.

The desktop window is 1024 × 768 and the TV layout is 1280 × 720. The host
uses a fake vault, an offline catalogue transport and one loopback stream.
The clock starts immediately before process launch. Readiness uses the
first raster finish that matches a painted frame with Home tiles and a
focused control. Arrow inputs enter through
Flutter key data. Search starts at the text field change callback. Each
rendered sample pairs the observed transition with the corresponding Flutter
frame’s raster finish time. Missing frames, incorrect guide selection or lost focus
fail the run. Compare warm launches against 3 s desktop and 5 s TV. Compare
100-action p95 against 100 ms and each local search against 500 ms.

Leaving the guide disposes the live browser and stops its session. For that
reason the final invocation keeps the guide visible and calls the app’s
`SearchLibrary` with `StoredSearch` during playback and publication. Its
`playing_search_us` values cover the first accessible results, excluding
Search UI paint. The idle `search_us` series includes Search UI paint.
The scrolling run reports how many of the 100 actions started before
publication completed.

The current probe requires active audio selection, the playing phase and a
single generation throughout the measurement. It matches changed image
identities under the mounted video preview to completed raster timings.
Both the rendered image and player position must advance during publication
and again after it completes. Report the longest, leading and trailing
gaps for each. A gap over one second fails this synthetic continuity check.
The shorter gaps remain visible in the output. Silent playback cannot
verify what a listener heard. The Linux TV layout does not
measure an Android TV device. The primary Mac and a lower-end physical TV
remain optional device checks using the same counts and targets.


### Cloud release baseline at `e151896`

The host used Flutter release mode on a virtual Linux display with software
rendering. The desktop and TV layouts ran on the same machine. Each launch
started a new process with a populated file. Warm Home and guide motion
were measured in a quieter period. The separate in-playback search series
ran under heavier contention. Results below include the misses.

| Metric | Desktop | TV layout |
| --- | ---: | ---: |
| Five launches, ms | 1448, 1029, 911, 838, 969 | 797, 698, 466, 417, 394 |
| Home p95 / max, 100 arrows, ms | 67.500 / 139.305 | 80.376 / 160.396 |
| Guide p95 / max, 100 arrows during playback and refresh, ms | **212.928** / 419.297 | 87.048 / 168.439 |
| Guide actions over 100 ms | 9 | 1 |
| Rendered Search range, five requests, ms | 109.854–195.351 | 107.397–164.648 |
| In-playback search use case range, five requests, ms | 203.872–339.635 | 227.961–**717.044** |
| Peak RSS while scrolling, bytes | 388,423,680 | 386,723,840 |
| Peak RSS during in-playback search, bytes | 393,818,112 | 398,716,928 |

All 100 moves per layout started during refresh and reached the intended
channel with focus retained. No process exhausted memory. The desktop
guide missed its focus target despite a 57.670 ms median. The slowest TV
search while playing exceeded 500 ms. Under additional CPU contention,
guide p95 reached 215.731 ms desktop and 173.387 ms TV. A further
in-playback search series reached 909.871 ms.

For desktop / TV scrolling respectively, refresh took 29.867 / 30.630 s,
position advanced 30.920 / 31.760 s and 756 / 794 changed video frames were
observed in the decoded feed. Those samples did not establish repaint.
The largest measured frame gaps were 265.663 / 165.738 ms. Each
run used one playlist open, one player generation and 21 segment requests,
with audio selected, no phase transitions during the measured interval
and no player failure. Silent playback leaves audible continuity unverified.

A separate synthetic SQL comparison of 100 paged offsets in one group
measured live listing p95 of 24.02 ms and movie listing p95 of 143.18 ms.
Starting from the group membership index yielded identical sample rows at
4.20 ms and 28.50 ms respectively. This comparison motivated the grouped
query change. These are SQL prototype timings. They do not establish the
cause of the periodic desktop stalls.

A follow-up instrumented guide run still measured 121.08 ms p95. Of the
15 inputs over 100 ms, 13 coincided with CPU throttling and one coincided
with a media segment request. These correlations do not identify a cause.

### Cloud release measurements at `6abe6f4`

The app version is commit `6abe6f4e5e9569eb038fb18893455b5eea47e3e0`.
This run used the same pinned SDK, AMD host, Linux kernel, architecture and
resource limits as the storage sample above, with Debian 13.7, a virtual
Linux display, software rendering and SQLite on tmpfs. Both snapshots
verified 20,000 channels, 100,000 movies, 20,000 series and 1,000,000 slots.

The AOT storage check imported in 8.168 s and refreshed in 10.944 s.
The file occupied 176,934,912 bytes. Peak process RSS was 65,519,616 bytes.
For 100 reads before and 100 during refresh, station window p95 was
0.33 / 0.27 ms and search p95 was 107.92 / 145.51 ms. Search maxima were
199.28 / 224.54 ms. All 100 concurrent searches began before publication
finished and included the cost of three invalidations.

| Release measurement | Desktop | TV layout |
| --- | ---: | ---: |
| Five focused launches, ms | 387.736, 450.553, 450.053, 372.231, 568.683 | 450.564, 369.203, 410.378, 460.575, 481.300 |
| Home p95 / max, 100 arrows, ms | **110.963** / 163.992 | **101.067** / 143.147 |
| Guide p95 / max, 100 arrows during playback and refresh, ms | **194.515** / 416.446 | 65.860 / 220.322 |
| Home / guide actions over 100 ms | 6 / 9 | 6 / 2 |
| Five rendered searches, min–max, ms | 104.674–274.972 | 109.360–165.867 |
| Five in-playback searches during refresh, min–max, ms | 103.041–162.699 | 135.297–179.224 |
| Peak RSS while scrolling, bytes | 381,784,064 | 385,708,032 |
| Peak RSS during in-playback search, bytes | 386,146,304 | 384,233,472 |

**Both Home runs and the desktop guide missed the focus target.**
All guide actions overlapped refresh and retained the expected selection
and focus. Across both layouts the two scrolling and two search runs each
passed the stricter continuity probe with one open, one generation, active
audio selection and no phase changes. The longest mounted image gap was
474.074 ms and the longest position gap was 418.295 ms. These observations
leave audible playback and physical device performance unverified.

#### Diagnostic traces

Separate instrumented desktop runs measured Home / guide p95 of
159.884 / 200.139 ms during parallel builds and 91.695 / 65.232 ms in a
quieter window. With three software raster workers and no parallel builds
the trace measured 72.965 / 86.766 ms. Periodic delays also appeared on
Home without playback and in an independent host timer. The traces do
not identify a single cause or supersede the release misses.

#### Repeatable Cloud comparison

Use the same four-CPU quota and 16 GiB limit with Mesa 25.0.7-2+deb13u1,
llvmpipe (LLVM 19.1.7, 256 bits). Confirm the renderer on the test display.
Set `export LP_NUM_THREADS=3` before launching. Three raster workers leave
capacity for the app, importer and player within the quota. Build both
binaries first and avoid concurrent compilers or other benchmarks. Keep
the release app, fixture counts, input cadence and probes unchanged.

Run **two complete passes** at one revision. For each pass run the AOT
storage check, seed a fresh private tmpfs directory and execute the full
two-layout loop above with a separate database copy for each playback run.
Keep the executable on a filesystem that permits execution. Record every
result by pass and layout, including missing samples, failures, maxima,
peak RSS and overlap counts. Inspect the numeric output even on a clean exit.

Apply the targets separately to each pass. Check all five launches against
3 s desktop and 5 s TV, each 100-arrow series against p95 below 100 ms
and each search against 500 ms. Retain the one-second continuity limit
and all selection, focus, count and publication checks. Never pool passes
or replace a miss with a faster run.
