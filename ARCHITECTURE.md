# Guidecast architecture

**Accepted direction** · Clean Architecture with separate packages per feature and layer, domain repository interfaces, explicit application use cases, local SQLite observations and Bloc-based Model–View–Intent (MVI). The Flutter host assembles the object graph through constructor injection.

The design must preserve three properties. The guide can be browsed without a network round trip. A single playback session survives a screen change. A locked title stays inaccessible even when a shortcut or a delayed operation tries to open it.

## Package boundaries

Use a [Dart pub workspace](https://dart.dev/tools/pub/workspaces) with a shared lockfile. Every implemented feature layer gets its own package, manifest, public API and tests. Start with the shared design library, then account setup. Add packages as their stories enter development. Omit a layer only if it has no responsibilities, such as a Home projection with no data of its own. Never combine implemented layers into a feature monolith.

```text
apps/guidecast/                    Flutter host, routes, native runners, composition root
packages/
  features/
    guide/
      guide_domain/                interval rules, channel mapping, repository contracts
      guide_application/           observe window, refresh guide, correct mapping
      guide_data/                  XMLTV import, SQLite queries, repository implementation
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
    storage/                       SQLite connection, migrations and transaction primitives
    transport/                     HTTP policy, cancellation and redaction
    design_system/                 sole public UI library, tokens and Material 3 adapters
```

| Package | Allowed dependencies | Responsibilities |
| --- | --- | --- |
| Feature domain | Pure Dart, core domain | Entities, value objects, rules, repository and capability interfaces. No platform types. |
| Feature application | Own domain, core and explicitly declared public domain contracts from other features | Use cases, orchestration, projections, access checks and failure mapping. Pure Dart. |
| Feature data | Own domain, narrowly declared account capabilities, shared infrastructure and platform packages | Implement interfaces. Translate provider payloads, database rows, native player events and secure storage calls. |
| Feature presentation | Own application and domain, shared core and design system, Bloc and Flutter | Typed intents, reducer, views, effects, focus and input translation. |
| Host | Public package entry points | Construct adapters and use cases, own lifetimes, attach routes, bridge lifecycle events and assemble migrations. |

Dependencies point towards contracts. Domain packages never import application, presentation, infrastructure or feature implementations. Expose a narrow public library in each package. Forbid cross-package imports of private src paths, implicit transitive imports and cycles. Enforce the matrix in CI by checking manifests and actual imports and exports, including relative paths. Add a failing-example test for the checker. Keep platform plugins, Flutter, SQL and JSON out of domain and application packages.

Cross-feature behaviour goes through domain contracts. Home observes library and catalogue projections. Search uses local queries restricted by the same visibility policy. No feature imports a sibling Bloc or concrete repository. Put shared IDs in core only when multiple features need them. Keep provider response types inside data packages.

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
- **Play.** A use case verifies membership and access just before dispatch. The player adapter resolves an ephemeral playback address through the account capability. Only a typed media reference and redacted status cross into presentation. Keep raw credentials and signed addresses out of state, equality comparisons, effects, logging and diagnostics.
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

- Add domain and use-case tests with repository fakes and a controlled clock. Run adapter contract tests on realistic fixtures, including migration and rollback where persistence changes.
- Assert Bloc state and effect sequences, subscribing before actions. Test cancellation, stale completions, failure and retry. Confirm rebuilds cannot duplicate playback or navigation.
- For UI work, pass the [design system checks](DESIGN_SYSTEM.md#required-checks). Exercise new components in the gallery and review desktop and TV snapshots. Never introduce a screen-local style or bypass the library.
- Run focused Flutter widget tests for focus, keyboard, pointer and D-pad equivalents. Validate playback and native lifecycle changes on applicable packaged targets using the [release checks](PLAN.md#release-checks).
- Check formatting, analysis, the package graph and affected tests in CI. Include dependants of changed contracts. Attach redacted evidence to the corresponding story or PR. Document new external dependencies and platform limitations.
