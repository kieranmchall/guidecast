# Offline subtitle matching · #141

The staged search ranked the intended file first in **8 of 10** synthetic cases. Four first choices had a unique lead and an exact item ID with no conflicting version clues. Six searches still needed review, including both cases where another file came first. The fixture never selects or applies subtitles.

Run the [comparison](../test/subtitle_matching_test.dart) from `packages/features/playback/playback_domain` with the resolved workspace and Dart 3.14.3.

```sh
dart test --reporter expanded test/subtitle_matching_test.dart
```

## Observed ranks

Each column uses the same ten invented files filtered by language and media type. The four baselines preserve catalogue order. ID means a synthetic IMDb or TMDB movie or individual episode key. Series uses a series ID plus season and episode. Zero means no results. −1 means results excluded the target.

| Query | Raw title | Clean title | ID | Series | Staged | Staged lead |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| Remake by ID | 2 | 2 | 1 | 0 | 1 | Likely |
| Noisy remake by year | 0 | 2 | 0 | 0 | 1 | Review |
| Alternate title | 0 | 0 | 0 | 0 | 1 | Review |
| Unknown year | 2 | 2 | 0 | 0 | 2 | Review |
| Release and frame rate | 3 | 3 | 3 | 0 | 1 | Likely |
| Unresolved cut | 3 | 3 | 3 | 0 | 3 | Review |
| Preferred language | 1 | 1 | 1 | 0 | 1 | Likely |
| Episode ID only | 0 | 0 | 1 | 0 | 1 | Likely |
| Series and number | 2 | 2 | 0 | 1 | 1 | Review |
| Renumbered special | 4 | 4 | 0 | −1 | 1 | Review |
| **First / nonempty** | **1/7** | **1/8** | **3/5** | **1/2** | **8/10** | |
| **Target found / cases** | **7/10** | **8/10** | **5/10** | **1/10** | **10/10** | |

The staged experiment rejects conflicting IDs, years and ordinary episode details before trying item ID, series and number, then cleaned or alternate title. It stops at the first nonempty stage. Removing the synthetic feed prefix and quality suffix recovered both remakes. Year separated them. Within a stage, release and frame rate each earn one point. Ties retain catalogue order, so the unknown remake and cut stay second and third.

The number-only lookup within a series returned the wrong special. Requiring its episode title excluded that file. A matching title in the same series and season zero surfaced the differently numbered special for review. Nine additional negative controls returned no candidates, including contradictory adjacent episode IDs and numbers, missing episode information, a conflicting remake year and an unavailable language.

## Limits

This small, deliberately ordered set measures the local hypotheses only. No service, account, media or player was used. File hashing remains unevaluated without safely available local bytes. Never open another stream for it or send provider URLs, credentials or paths. Before choosing production criteria, verify the [API search guidance](https://ai.opensubtitles.com/api-docs), [episode ordering notes](https://blog.opensubtitles.com/opensubtitles/one-episode-many-numbers-how-opensubtitles-handles-episode-ordering) and current usage, download and caching limits. These references were unavailable for offline verification. Service failures, playback, caption timing and persistence remain outside this checkpoint.
