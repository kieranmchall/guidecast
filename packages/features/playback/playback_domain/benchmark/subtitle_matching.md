# Offline subtitle matching · #141

The staged search ranked the intended file first in **12 of 14** synthetic cases. Four earned a likely label through a unique lead, an exact item ID and agreement on every supplied series key and version clue. Ten searches still needed review, including both cases where another file came first. The fixture never selects or applies subtitles.

Run the [comparison](../test/subtitle_matching_test.dart) and [ranking tests](../test/subtitle_ranking_test.dart) from `packages/features/playback/playback_domain` with the resolved workspace and Dart 3.14.3.

```sh
dart test --reporter expanded test/subtitle_matching_test.dart test/subtitle_ranking_test.dart
```

## Observed ranks

Each column uses the same ten invented files. The [domain ranker](../lib/subtitle_matching.dart) receives the mixed catalogue and enforces language and media type itself. The four baselines preserve catalogue order. ID means a synthetic IMDb or TMDB movie or individual episode key. Series uses a series ID plus season and episode. Zero means no results. −1 means results excluded the target.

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
| Movie title contradicts exact ID | 3 | 3 | −1 | 0 | 1 | Review |
| Movie ID from another source | 2 | 2 | 0 | 0 | 1 | Review |
| Episode and series IDs from other sources | 2 | 2 | 0 | 0 | 1 | Review |
| Exact episode with unverified series ID | 2 | 2 | 1 | 0 | 1 | Review |
| **First / nonempty** | **1/11** | **1/12** | **4/7** | **1/2** | **12/14** | |
| **Target found / cases** | **11/14** | **12/14** | **6/14** | **1/14** | **14/14** | |

The staged experiment rejects conflicting IDs within one source, incompatible titles, years and ordinary episode details before trying item ID, series and number, then cleaned or alternate title. It stops at the first nonempty stage. Removing the synthetic feed prefix and quality suffix recovered both remakes. Year separated them. Within a stage, evidence for a supplied year or series takes priority over missing information. Release and frame rate then earn one point each. Ties retain catalogue order, so the unknown remake and cut stay second and third.

An exact movie ID pointed to the wrong title. The staged search required a match to the cleaned primary or alternate name when supplied. That excluded the ID hit and surfaced the intended release for review. The fixture cannot map IMDb keys to TMDB keys, so a different source leaves identity unresolved. Title and year or episode details still recovered the target. Even an exact episode ID needed review when its series key was unverifiable.

The number-only lookup within a series returned the wrong special. Requiring its episode title excluded that file. A matching title in the same series and season zero surfaced the differently numbered special for review. Twelve additional negative controls returned no candidates, including mixed movie and episode IDs, an unknown same-source movie ID, a contradictory title without a fallback, contradictory adjacent episode IDs and numbers, missing episode information, a conflicting remake year and an unavailable language.

## Interpreting alternatives

The ranker returns indices into the input list, the matching stage and a reason for review where applicable. An index is valid only for that list. The caller must wait for a viewer choice, even for a likely lead. Renumbered specials require a matching series ID and episode title, and always need review.

The additional tests include mixed languages and regions, malformed keys, contradictory titles, mixed media, missing years, adjacent episodes, indistinguishable cuts and fractional frame rates. For example, a decimal rate of 23.976 agrees with 24000/1001 to within half a thousandth of a frame per second. A 24 fps release stays a distinct alternative. The caller can retain information such as hearing-impaired captions on each file without changing the timing score.

## Limits

This small, deliberately ordered set measures the local hypotheses only. No service, account, media or player was used. File hashing remains unevaluated without safely available local bytes. Never open another stream for it or send provider URLs, credentials or paths. Before choosing production criteria, verify the [API search guidance](https://ai.opensubtitles.com/api-docs), [episode ordering notes](https://blog.opensubtitles.com/opensubtitles/one-episode-many-numbers-how-opensubtitles-handles-episode-ordering) and current usage, download and caching limits. These references were unavailable for offline verification. Service failures, playback, caption timing and persistence remain outside this checkpoint.
