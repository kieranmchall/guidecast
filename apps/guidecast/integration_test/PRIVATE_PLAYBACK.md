# Private playback review

Only the trusted Guidecast Cloud coordinator runs the private command. A reviewer asks for the exact Git revision and the cases below. Reviewers, workers, forks and GitHub Actions never receive the dedicated login. Keep the older restricted playback command and catalogue check separate. Neither provides this evidence.

## Before running

1. Verify the owner, same-repository branch, full commit SHA and clean candidate against current main. Review source, dependency lock, native build hooks, scripts, generated inputs and the harness for safety. Require independent code clearance. Use an isolated, fresh checkout, pinned Flutter and trusted native dependencies. A branch movement invalidates results. Stop any superseded process before proceeding.
2. Run `bash tool/check.sh` without credentials. Its fixture executable uses a synthetic revision, loopback server, generated media and a disposable home. Never use its output as private evidence.
3. Verify that the environment permits the production player's public-address-pinned socket for the provider and any delegated media. The command refuses configured proxies before login. A mandatory proxy cannot currently be combined with the player's pinned socket. Do not remove proxy settings, change bypass lists or route around a refusal. Report a routing blocker and keep the PR open.
4. With all three provider variables absent, run `bash apps/guidecast/integration_test/build_private_playback.sh` from the repository root. The build checks the clean Git state on either side of compilation and embeds the commit. Use only the freshly built bundle from this reviewed tree. Never use a partial or stale build.

## One case per invocation

The outcome reviewer requests `liveHls` and `liveTs` for shared live transport, `movie` for films and `episode` for series. Request all four for shared player, resolver, policy or harness changes. For specific containers request `movieMp4`, `movieMkv`, `episodeMp4` or `episodeMkv`. Check affected behaviour on the actual candidate, including any further case-specific requirements. Validate this harness on its own reviewed candidate before relying on it.

Only the private runtime receives the dedicated `XTREAM_BASE_URL`, `XTREAM_USERNAME` and `XTREAM_PASSWORD` from the vault. No command arguments, shell tracing, logs, credential files or personal accounts. Set the non-secret `GUIDECAST_REVIEW_HEAD` to the independently verified 40-character candidate SHA and `GUIDECAST_PLAYBACK_CASE` to the single requested case. Disable core dumps, discard stderr and invoke only `build/private/bundle/bin/private_playback`. The runner rejects CI and a mismatched revision. Verify the head again before accepting output.

Serialise all provider work across jobs. Keep the usual private home and its shared `.guidecast-playback.lock` unchanged. Authentication must report zero active connections both before importing and immediately before tuning. Stop the batch on unavailable evidence, busy, unknown activity, backoff, refusal, denial or failure. Never retry a rejected login, trigger a fallback tune, disrupt an existing stream or proceed to another case after a refusal. On cancellation or supersession send SIGTERM, await cleanup and discard the result.

## Evidence

The command imports only the selected section in memory, checks catalogue visibility and group access and uses the application's production session, resolver and libmpv with silent audio. An explicitly configured HTTP provider grants consent for that origin alone. TLS, destination validation, DNS pinning and isolation stay in the player. The check accepts only new native video frames, at least two seconds of advancing playback and a selected audio track. An on-demand case also requires a seek to 90 seconds, another successful range response, fresh video and renewed advancement. A short or fully cached item cannot establish this evidence. Hardware picture, speakers and A/V sync require separate verification.

Retain only the JSON fields `revision`, `case`, `decoded`, `advanced`, `audio`, `cleanup` and `result`. Never retain raw logs, provider data, media or screenshots. Accept only exit 0 with the requested SHA and case, all four boolean fields true and `result` equal to `passed`. Exit 64 indicates refusal or a stale revision, 77 indicates unavailable evidence and 1 indicates failure. Any missing, extra, invalid or stale output blocks the merge. The outcome reviewer must inspect the redacted record and explicitly clear each requested case. Repeat the review and required checks whenever the candidate changes.
