# Guidecast architecture

**Accepted direction** · Clean Architecture with separate packages per feature and layer, domain repository interfaces, explicit application use cases, local SQLite observations and Bloc-based Model–View–Intent (MVI). The Flutter host assembles the object graph through constructor injection.

The design must preserve three properties. The guide can be browsed without a network round trip. A single playback session survives a screen change. A locked title stays inaccessible even when a shortcut or a delayed operation tries to open it.

## Package boundaries

Use a [Dart pub workspace](https://dart.dev/tools/pub/workspaces) with a shared lockfile. Every implemented feature layer gets its own package, manifest, public API and tests. Start with the shared workspace, design library and independent infrastructure contracts. Add packages as their stories enter development. Omit a layer only if it has no responsibilities, such as a Home projection with no data of its own. Never combine implemented layers into a feature monolith.

```text
apps/guidecast/                    Flutter host, routes, native runners, composition root
packages/
  features/
    guide/
      guide_domain/                interval rules, channel mapping, repository contracts
      guide_application/           observe window, refresh guide, correct mapping
      guide_data/                  XMLTV import, typed local queries, repository implementation
      guide_presentation/          guide Bloc, intents, state, effects and Flutter views
    account/                       same four-package pattern
    catalogue/
    playback/
    library/
    protection/
    home/
    search/
  shared/
    core_domain/                   typed IDs, shared failures and clock abstractions
    network/                       network_core, network_dio, network_testing
    database/                      database_core, database_sqlite, database_testing
    vault/                         vault_core, vault_platform, vault_testing
    player/                        player_core, player_mpv, player_testing
    design_system/                 sole public UI library, tokens and Material 3 adapters
```

| Package | Allowed dependencies | Responsibilities |
| --- | --- | --- |
| Feature domain | Pure Dart, core domain | Entities, value objects, rules, repository and capability interfaces. No platform types. |
| Feature application | Own domain, core and explicitly declared public domain contracts from other features | Use cases, orchestration, projections, access checks and failure mapping. Pure Dart. |
| Feature data | Own domain, declared account capabilities and public infrastructure cores | Implement repository interfaces. Map provider payloads, typed local records, player events and vault results to domain values. |
| Feature presentation | Own application and domain, shared core and design system, Bloc and Flutter | Typed intents, reducer, views, effects, focus and input translation. |
| Host | Public package entry points | Construct adapters and use cases, own lifetimes, attach routes, bridge lifecycle events and request database initialisation. |

Dependencies point towards contracts. Domain packages never import application, presentation, infrastructure or feature implementations. Expose a narrow public library in each package. Forbid cross-package imports of private src paths, implicit transitive imports and cycles. Enforce the matrix in CI by checking manifests and actual imports and exports, including relative paths. Add a failing-example test for the checker. Keep platform plugins, Flutter, SQL and JSON out of domain and application packages.

Cross-feature behaviour goes through domain contracts. Home observes library and catalogue projections. Search uses local queries restricted by the same visibility policy. No feature imports a sibling Bloc or concrete repository. Put shared IDs in core only when multiple features need them. Keep provider response types inside data packages.

## Replaceable infrastructure

Feature repositories depend on four small, typed interfaces. Each interface lives in its own pure Dart package. Only the host composition root chooses production implementations and supplies them through constructors. Switching a vendor changes the adapter, package registration and host wiring. Existing repositories, use cases, Blocs and screens must still compile unchanged.

| Story | Contract | First production adapter | Test package |
| --- | --- | --- | --- |
| [#33 Networking](https://github.com/kieranmchall/guidecast/issues/33) | `network_core` · NetworkClient and OriginPolicy | `network_dio` using [Dio](https://pub.dev/packages/dio) | `network_testing` |
| [#34 Local database](https://github.com/kieranmchall/guidecast/issues/34) | `database_core` · LocalDatabase with typed query and transaction interfaces | `database_sqlite` using [SQLite](https://www.sqlite.org/lang_transaction.html) | `database_testing` |
| [#35 Secure storage](https://github.com/kieranmchall/guidecast/issues/35) | `vault_core` · CredentialVault | `vault_platform` using the OS credential store | `vault_testing` |
| [#36 Playback](https://github.com/kieranmchall/guidecast/issues/36) | `player_core` · PlayerEngine and player capabilities | `player_mpv` using [libmpv](https://mpv.io/) and a private byte stream | `player_testing` |

### Dependency rules

- The feature domain owns business-facing interfaces such as AccountRepository and PlaybackSession. Feature data implements them by combining the relevant infrastructure contracts. An account repository can call NetworkClient and CredentialVault. Its consumers see only domain results.
- Each infrastructure core contains its own value objects, cancellation and failure semantics. It can use pure shared IDs and clock abstractions. It cannot import another implementation, a feature, a vendor SDK or Flutter. Production adapters implement their own core. The native player adapter can additionally consume the public network origin policy.
- A feature data package sees only the public infrastructure cores it uses. Keep DTOs and Xtream parsing in feature data. Keep SQL, plugin exceptions, network client objects and native playback handles in their implementation packages. Convert adapter failures to typed domain failures before returning from a repository.
- The host constructs one client, database, vault and engine for the active session, with an app-scoped playback coordinator. Inject clocks, cancellation and configuration explicitly. Cancel work and dispose resources on session replacement or reset. Never construct adapters during a widget build.
- Each test package imports its contract and exposes a deterministic fake plus reusable contract tests. Include test packages only as development dependencies. Adapter tests supply factories to the same suite. Use integration tests for guarantees a fake cannot establish.

### Diagnostic codes

Apply this contract as error paths are added or changed. Carry the operation, stage and most specific known cause as typed values from the adapter through the domain to presentation and private diagnostics. Give distinct causes or remedies distinct codes. For an unknown cause, preserve the known operation and stage and use an explicit safe fallback. A network failure never establishes password rejection.

Maintain an allowlisted mapping to short codes. Keep each meaning stable across releases and translations. Never derive a code from an enum position or message, or reuse a retired code. Use shared design components to explain the failure in plain language, offer a safe recovery action when known and show the code users can quote. Keep diagnostics out of normal playback.

Use only bounded, allowlisted values in codes, messages, logs and telemetry. Exclude raw exceptions, URLs, hosts, request data, credentials, tokens, identifiers and media. The private playback verifier maps failures to fixed values in its existing `result` field. Preserve all seven fields and every review and evidence requirement.

A viewer can explicitly choose **Show URL** on a locally blocked poster. This on-device view is separate from the explanation and diagnostics. Show only a checked static original, mask ambiguous path components and withhold sensitive sources. Never reconstruct a provider address or expose a filtered import or redirect. Recheck visibility on reveal and dismiss on access or catalogue changes. Do not open, fetch, copy, log or export the address.

These illustrative user-facing codes for [#101](https://github.com/kieranmchall/guidecast/issues/101) and [#104](https://github.com/kieranmchall/guidecast/issues/104) describe failures under the existing redirect policy. Keep the verifier’s fixed result values.

| Example UI code | Operation | Stage | Known cause |
| --- | --- | --- | --- |
| `P201` | Seek read | Response | The provider changed the media host |
| `P202` | Seek read | Response | The provider changed only the media port |
| `P203` | Open | Response | The media host issued an onward redirect |
| `P204` | Open | Response | The provider supplied an invalid redirect target |

Use focused tests to pin each mapping across layers and locales. Verify distinct causes and the unknown-cause fallback. Inject synthetic markers and assert none appear in output. For UI changes, check the explanation, recovery action and code on desktop and TV.

### Networking

NetworkClient accepts typed requests and returns status, headers and a cancellable byte stream. Centralise connection reuse, timeout budgets, bounded exponential backoff, connectivity failures, HTTPS checks and sanitised diagnostics. Retry only safe, transient failures within the request budget. Never retry an authentication rejection, a policy refusal or a cancelled operation. Once a consumer has received body bytes, report interruption so the importer can discard staging and explicitly restart. Do not buffer a complete guide in memory.

All app-managed requests, including artwork, use this boundary. Use a shared OriginPolicy for explicit insecure-origin consent, redirect checks and credential forwarding. Apply it before dispatch, including after redirects. Test with controlled servers and fake time. Verify cancellation, retry limits, redaction and that refused destinations receive no traffic.

### Local database

LocalDatabase exposes bounded typed reads, change streams, transactions and reset. Provide operations for each needed record family as it lands. Avoid generic SQL strings or database-driver types in the interface. The SQLite adapter owns schema versions, migrations, indexes, range queries, staging and commit notifications. The catalogue and guide repositories decide which validated data is ready to publish. A rollback preserves the last complete snapshot and sends no partial updates.

Run the same range, paging, isolation and observation tests against the in-memory fake and SQLite. Separately test real file reopen, migration failure, upgrades, account reset and large datasets. A future engine change must include a local data migration and rollback plan before it can replace SQLite.

### Secure storage

CredentialVault supports typed read, replace, delete and clear operations. Use macOS Keychain first, Windows Credential Manager in the Windows installer story and Keystore-backed protection in the Android TV setup story. Distinguish a missing key from denial, unavailability or failed writes. Never silently fall back to plaintext. Treat provider credentials, secret guide URLs and the protected PIN verifier as private. Never store the original PIN.

Validate before replacement. Preserve the working login on failure and make reset safe to repeat. If a reset is interrupted, block restoration until deletion completes. Test failure paths with a fake and verify persistence, deletion and backup exclusion with isolated synthetic records on each target.

### Playback

PlaybackSession owns access checks, retry decisions, current item, generation and history. Its data implementation invokes PlayerEngine for open, stop, pause, seek, track selection and disposal. Observe typed capabilities and events so an engine can report unsupported operations without exposing plugin types. Resolve temporary media addresses through an injected source resolver in the data layer. The engine has no access to the account repository or vault.

Keep the Flutter surface bridge outside the pure Dart contract. The adapter supplies an unstyled surface factory to the host, which binds it to the design library’s video slot. The design library owns layout and controls. Reuse one engine across preview and full screen. Test stale completions and command ordering with a scripted engine and verify video continuity in each real renderer.

Default to GPU presentation for every resolution and every video surface, including when decoding in software. Keep the same texture across preview and full screen. The platform adapter owns buffers, renderer selection and a bounded software fallback. A presentation failure must never open a second stream. Verify frame consumption by the renderer independently of decode progress, audio and playback time. See [the Mac output checks](packages/shared/player/README.md#mac-video-output).

The native engine fetches media independently of Dio. Verify its policy enforcement on manifests, redirects, segments, subtitles and secondary requests. If a backend cannot enforce required origin, TLS or redaction rules, block that path and document the compatibility gap. A test of the HTTP client alone cannot prove player behaviour.

### Enforcement and delivery

Add manifest and resolved import checks to CI with each contract. Reject direct vendor dependencies, alternate access through aliases or exports, concrete adapters in features, vendor types in public contracts and testing dependencies in release artifacts. Include positive and negative fixtures. Demonstrate replacement by running unchanged consumer tests with production and fake bindings.

Start the shared workspace in [#32](https://github.com/kieranmchall/guidecast/issues/32). The three non-visual adapters can progress as soon as the workspace exists. Sign-in needs the design library, networking and vault. Import also needs the database. The player needs the shared origin policy and video slot, then joins the catalogue for live viewing. Windows and Android TV supply and validate their bindings in the existing platform stories.

## Design library boundary

The [design system contract](DESIGN_SYSTEM.md) applies to the host and every feature presentation package. All visual references go through the public shared design library. Only that library may build visual Flutter primitives, consume Material 3 or define visual values. Feature packages compose semantic components, supply data and dispatch intents. Flutter access outside the library is limited to approved non-visual plumbing. The library cannot import features, Blocs or application logic.

Establish the workspace, library package, component gallery and CI enforcement in [story #32](https://github.com/kieranmchall/guidecast/issues/32). Implement the first real screen in [story #1](https://github.com/kieranmchall/guidecast/issues/1). Add specialised components to the library in the stories that need them.

## Ownership and data flow

| Owner | Public responsibility |
| --- | --- |
| Account | Validate the single login, restore a session, replace an identity and coordinate reset. CredentialVault handles private material. |
| Catalogue | Channel, film, series, season and episode records. Local windowed lists, detail lookup and explicit import operations. |
| Guide | Guide sources, programmes, indexed interval queries, assignments and offsets. |
| Library | Favourites, hidden groups, ordering, watch positions, watched markers and later local groups or aliases. |
| Protection | Persistent lock membership, PIN verification, expiring in-memory unlocks and shared access decisions. |
| Playback | One PlaybackSession, player capabilities, selected item, generation, tracks, previous successful tune and playback events. |
| Home and Search | Compose bounded, access-filtered read models. Neither owns a second copy of the catalogue. |

Repository interfaces describe the needs of consumers. Prefer operations such as watchGuideWindow, watchFavourites and savePosition over generic table operations. Implement them in feature data packages. Bind implementations at startup through constructors. Give use cases only their required interfaces. No global service locator or database access from widgets.

- **Observe.** Local SQLite is the source of truth for browsing. A use case subscribes to a bounded local query and the current access policy. Emit only visible projections. Opening a screen must never implicitly trigger a network read from a repository getter.
- **Refresh.** A scheduled, manual or initial intent calls RefreshCatalogue or RefreshGuide. The use case coordinates timing and concurrency. The data adapter authenticates, streams, validates and stages a section, then commits it atomically. Queries observe committed changes. Keep last-good results visible on error. Detail loads use explicit application commands and populate local records.
- **Play.** A use case verifies membership and access just before dispatch. The playback data layer resolves an ephemeral playback address through the injected source resolver. Only a typed media reference and redacted status cross into presentation. Keep raw credentials and signed addresses out of state, equality comparisons, effects, logging and diagnostics.
- **Reset.** Invalidate the account generation, suspend subscriptions, stop playback and cancel work before clearing secrets and storage. Ignore late callbacks from prior generations. Make a partially interrupted reset finish before any old data can be displayed.

## MVI contract

Use [bloc](https://pub.dev/packages/bloc) for feature stores and [flutter_bloc](https://pub.dev/packages/flutter_bloc) for Flutter bindings. Own one store per feature scope. Provide the app-scoped session, repositories and player through the composition root. Dispose feature subscriptions, timers and effect listeners when their scope ends. Navigating between preview and full screen must never dispose the player.

1. Map pointer, keyboard and D-pad actions to identical typed intents. Translate native key codes only at the UI boundary.
2. A Bloc dispatches use cases and turns asynchronous results into typed internal events. Reduce each event and the current immutable state to the next state with a pure reducer. Represent loading, visible data, partial failure and retry affordances explicitly.
3. Render state using selectors to limit rebuilds. Store typed focus anchors and a visible window in state. Keep Flutter focus handles, native player objects and unbounded collections outside it.
4. Deliver transient navigation, messages and focus requests through a separate, non-replaying typed effect stream with one active view listener. Do not repeat an effect on rebuild. Keep durable decisions such as pending PIN challenges and access state in state so a lost effect cannot grant access.
5. Use explicit concurrency policies. Bloc events are concurrent by default. Route state mutations through a single serial reducer queue per store, with no long I/O in that queue. Cancel superseded search and tune work and ignore obsolete results by generation. Coalesce refresh requests per source. Serialize ordered writes. Give relock and reset immediate invalidation authority over outstanding work.

### A channel selection from end to end

| Incoming event | Decision | Observable result |
| --- | --- | --- |
| Focus moves from A to B | Update the focused programme only | A continues in the preview |
| Select current programme B | Check access, then request tune B if allowed | A stops, B loads and a successful tune updates history |
| Select B again while playing | Reuse the active session | Full screen opens with no new media request |
| Back | Restore the guide anchor | B continues in preview |
| A stale event arrives from A | Reject the old generation | B remains active |
| B becomes locked | Invalidate access, cancel requests, stop B and clear protected projections | Focus returns to a safe location without exposing B |

## Definition of done for every story

- For infrastructure changes, run the [shared contract and boundary checks](#enforcement-and-delivery) plus adapter-specific integration tests. Confirm production and test bindings require no feature changes.
- Add domain and use-case tests with repository fakes and a controlled clock. Run adapter contract tests on realistic fixtures, including migration and rollback where persistence changes.
- Assert Bloc state and effect sequences, subscribing before actions. Test cancellation, stale completions, failure and retry. Confirm rebuilds cannot duplicate playback or navigation.
- For UI work, pass the [design system checks](DESIGN_SYSTEM.md#required-checks). Exercise new components in the gallery and review desktop and TV snapshots. Never introduce a screen-local style or bypass the library.
- Run focused Flutter widget tests for focus, keyboard, pointer and D-pad equivalents. Validate playback and native lifecycle changes on applicable packaged targets using the [release checks](PLAN.md#release-checks).
- Check formatting, analysis, the package graph and affected tests in CI. Include dependants of changed contracts. Attach redacted evidence to the corresponding story or PR. Document new external dependencies and platform limitations.
