# Guidecast

A personal Xtream Codes player for Mac, Android TV and Windows. One provider login, one local playlist and a large-screen interface designed for a remote, keyboard or mouse.

**In development.** The [project plan](PLAN.md) defines the viewing experience, data model, device targets and release checks. The [architecture](ARCHITECTURE.md) sets the module boundaries, repository contracts and MVI flow. The [design system](DESIGN_SYSTEM.md) governs every control, layout and visual value.

[Open stories](https://github.com/kieranmchall/guidecast/issues) · [Milestones](https://github.com/kieranmchall/guidecast/milestones)

## Where to start

The Dart workspace and shared design library begin with [#32](https://github.com/kieranmchall/guidecast/issues/32). Develop the [replaceable infrastructure](ARCHITECTURE.md#replaceable-infrastructure) alongside it. Sign-in needs networking and the vault. Import needs local storage. Live viewing needs the player and imported channels. After sign-in, navigation and catalogue work can proceed independently. Test the player on older hardware early. The first end-to-end viewing path is sign-in → local channels → programme guide → preview → full screen. The Mac release also needs films, series, personalisation and protection.

## Development

Use Flutter **3.50.3** with its bundled Dart **3.14.3**. Run `./tool/check.sh` from the repository root for the same locked dependency, formatting, analysis, boundary and widget checks as CI. Register each new package in the root workspace list. Commit the shared lockfile. The standalone analyzer checks resolved symbols and package ownership. Fixtures in `tool/fixtures` use the naming convention `case.scope.expected-rule.fixture`. Each must compile and trigger the specified rule or pass without findings.

Start with the [component gallery](examples/gallery/lib/main.dart). It uses synthetic content and never contacts a provider. Import only `package:design_system/design_system.dart` for app UI. The design library uses Flutter's official `material_ui` package internally. The host supplies the video surface as a widget factory without introducing a player dependency here.

Run `flutter test` inside `examples/gallery` to compare the [desktop and TV captures](examples/gallery/test/goldens) with SDK fonts and icons. Review both normal and enlarged text, Tab and arrow traversal, Select, Enter and pointer activation. For intentional visual changes, use the pinned Linux SDK and run `flutter test --update-goldens` there, review the resulting images, then rerun the root checks. CI only compares images. These tests simulate remote input. Native playback, packaging and physical devices require their respective target checks.

See the [network boundary](packages/shared/network/README.md) for host wiring, HTTP consent, retry limits, cancellation and the OpenSSL test dependency.

See the [credential vault](packages/shared/vault/README.md) for account scoping, recovery and macOS Keychain tests.

See [local library storage](packages/shared/database/README.md) for staged refreshes, migration and SQLite checks.

See the [playback adapter](packages/shared/player/README.md) for required libmpv, Clang and FFmpeg dependencies, transport limits and renderer checks.

See [account setup](packages/features/account/README.md) for sign-in, consent, offline restoration and simulator coverage.

See [signed-in navigation](packages/features/navigation/README.md) for input mapping, focus restoration and the desktop and TV captures.

See [catalogue import](packages/features/catalogue/README.md) for setup, section retries, offline browsing and simulated desktop and TV evidence.

### Trusted Guidecast Cloud validation

On a reviewed revision in the private Guidecast Cloud environment, run
`./tool/check_cloud.sh` from the repository root. Use the same command locally
with the pinned SDK and native dependencies. Provide only `XTREAM_BASE_URL`
(the provider base, including its scheme, without a query or API filename),
`XTREAM_USERNAME` and `XTREAM_PASSWORD` through the private process environment
for the dedicated test account. Never use command arguments, environment files,
a personal login, shell tracing or request logging.

The trusted entry point runs the synthetic suite and builds the standalone
command with the provider variables removed. It then runs
`build/provider/bundle/bin/xtream_provider` automatically. Only this last
process needs the three values. A missing value returns 77 and reports the
missing keys as **not run**. Never count a skip as a provider pass. A refusal
returns 64 and a failed check returns 1. Keep credentials out of untrusted
jobs entirely. Ordinary CI and `./tool/check.sh` exercise the command against
loopback only. The trusted entry point and command refuse CI and GitHub Actions.

**HTTP exposes credentials in transit.** Supplying an explicit HTTP base for
this check grants consent for that origin alone. The app's consent rules are
unchanged. TLS verification stays enabled. No redirects or retries are allowed.
The command authenticates once, stops on a busy or rejected account, then
imports categories and listings for live TV, movies and series and checks each
SQLite snapshot. An empty snapshot is distinct from a malformed response.
There is no guide, artwork, media or playback request. The isolated vault is
cleared and the temporary database directory including sidecars is removed on
completion, failure, interrupt or termination. Keep only the revision and
redacted stage outcomes. Never archive temporary files.

## Story index

The order below is a suggested sequence. Each issue links to its actual prerequisites. Track progress on the issues.

### 1 · Mac viewing experience

Install the personal Mac app and use live TV, movies and series with one local playlist. [View milestone](https://github.com/kieranmchall/guidecast/milestone/1)

- [#32 · Use consistent controls, margins and focus across every screen](https://github.com/kieranmchall/guidecast/issues/32)
- [#33 · Connect to my provider reliably through a replaceable network client](https://github.com/kieranmchall/guidecast/issues/33)
- [#35 · Remember my login securely through a replaceable credential vault](https://github.com/kieranmchall/guidecast/issues/35)
- [#34 · Keep my library intact through refreshes with replaceable local storage](https://github.com/kieranmchall/guidecast/issues/34)
- [#36 · Keep one playback session across preview and full screen with a replaceable player](https://github.com/kieranmchall/guidecast/issues/36)
- [#1 · Sign in once with my Xtream Codes account](https://github.com/kieranmchall/guidecast/issues/1)
- [#2 · Navigate the same large-screen layout with keys, remote or mouse](https://github.com/kieranmchall/guidecast/issues/2)
- [#3 · Import my channels, movies and series into a local library](https://github.com/kieranmchall/guidecast/issues/3)
- [#4 · Keep my library current without losing it on a failed refresh](https://github.com/kieranmchall/guidecast/issues/4)
- [#5 · Watch a channel in a built-in player](https://github.com/kieranmchall/guidecast/issues/5)
- [#6 · Load the provider TV guide and keep it available offline](https://github.com/kieranmchall/guidecast/issues/6)
- [#7 · Read a timeline of what is on now and next](https://github.com/kieranmchall/guidecast/issues/7)
- [#8 · Preview a live channel and expand it without restarting](https://github.com/kieranmchall/guidecast/issues/8)
- [#9 · Switch quickly between live channels and return to the previous one](https://github.com/kieranmchall/guidecast/issues/9)
- [#10 · Add a second XMLTV guide without adding a playlist](https://github.com/kieranmchall/guidecast/issues/10)
- [#11 · Correct the schedule and time offset for a channel](https://github.com/kieranmchall/guidecast/issues/11)
- [#12 · Browse film posters and play a movie](https://github.com/kieranmchall/guidecast/issues/12)
- [#13 · Browse series by season and play an episode](https://github.com/kieranmchall/guidecast/issues/13)
- [#14 · Choose an audio language and subtitles during playback](https://github.com/kieranmchall/guidecast/issues/14)
- [#15 · Resume unfinished movies and episodes and manage watched status](https://github.com/kieranmchall/guidecast/issues/15)
- [#16 · Continue to the next episode with a cancellable countdown](https://github.com/kieranmchall/guidecast/issues/16)
- [#17 · Keep my favourite channels, movies and series together](https://github.com/kieranmchall/guidecast/issues/17)
- [#18 · Hide and rearrange provider groups](https://github.com/kieranmchall/guidecast/issues/18)
- [#19 · Lock groups with a private PIN and recover access](https://github.com/kieranmchall/guidecast/issues/19)
- [#20 · Search channels, programmes, movies and series together](https://github.com/kieranmchall/guidecast/issues/20)
- [#21 · Open Guidecast on a personal home screen](https://github.com/kieranmchall/guidecast/issues/21)
- [#22 · Keep protected titles out of every shortcut and preview](https://github.com/kieranmchall/guidecast/issues/22)
- [#23 · Correct my login or replace the single playlist safely](https://github.com/kieranmchall/guidecast/issues/23)
- [#24 · Browse a large library smoothly while video plays](https://github.com/kieranmchall/guidecast/issues/24)
- [#25 · Install and upgrade a private Mac build on Intel and Apple silicon](https://github.com/kieranmchall/guidecast/issues/25)

### 2 · Android TV

Use the full experience from a remote on a sideloaded Android TV build. [View milestone](https://github.com/kieranmchall/guidecast/milestone/4)

- [#28 · Sideload and set up Guidecast with my TV remote](https://github.com/kieranmchall/guidecast/issues/28)
- [#29 · Watch and manage the complete library with a D-pad](https://github.com/kieranmchall/guidecast/issues/29)

### 3 · Windows

Bring the same library and controls to Windows with a private installer. [View milestone](https://github.com/kieranmchall/guidecast/milestone/2)

- [#26 · Install Guidecast and keep my library on Windows](https://github.com/kieranmchall/guidecast/issues/26)
- [#27 · Watch live TV and on-demand titles from my Windows PC](https://github.com/kieranmchall/guidecast/issues/27)

### 4 · Later personalisation

Add custom live groups and local channel edits after the three platform releases. [View milestone](https://github.com/kieranmchall/guidecast/milestone/3)

- [#30 · Build my own channel groups](https://github.com/kieranmchall/guidecast/issues/30)
- [#31 · Rename and reorder channels locally](https://github.com/kieranmchall/guidecast/issues/31)
