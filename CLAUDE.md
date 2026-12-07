# CLAUDE.md

Guidance for agents working **on** this repository (contributors). Agents **using** the kit should read `SKILL.md` and `AGENTS.md`.

## What this repo is

Meta Ads Kit is a SKILL.md agent skill for daily Meta ads operations: read-only reporting (the 5 daily questions, bleeders, winners, fatigue, pacing), gated changes (propose → explicit yes → apply), ad copy and PAUSED ad creation, Pixel/CAPI tooling, and an optional handoff to StealAds for fresh creative.

It is bash + jq + curl. There is no server, build step or package manager. Python 3 (stdlib only) is used for the eval harness and its shims. Don't add dependencies without discussing first.

## Commands

```bash
./evals/run.py                     # full offline eval suite: must end "RESULT: N passed, 0 failed"
./scripts/build-goldens.sh         # regenerate examples/golden/* after an intended output change
./scripts/build-goldens.sh --check # fail if goldens are stale
./scripts/test/test_live_adapter.sh
META_KIT_MODE=mock ./run.sh daily-check
./install.sh --target "$(mktemp -d)" --dry-run
```

`shellcheck -S warning` runs in CI on Linux; run it locally if you have it.

## Architecture

```
run.sh                      router (incl. stealads-handoff)
scripts/meta-kit.sh         commands, global options, report rendering (one jq program per report)
scripts/lib/config.sh       .env/config resolution, modes, thresholds, currency, time helpers
scripts/lib/graph.sh        the only Graph seam: mk_graph_request (header auth, pagination, error mapping)
scripts/lib/live-adapter.sh Graph reads -> internal schema meta-ads-kit/insights@2
scripts/lib/meta-cli.sh     snapshots, mock fixtures, doctor, meta CLI resolution
scripts/lib/analysis.jq     bleeders, winners, fatigue, efficiency, pacing, refresh_needed
scripts/lib/safety.sh       propose / apply / audit (the only mutation path)
scripts/stealads-handoff.sh local StealAds handoff file (no network of its own)
skills/*/SKILL.md           sub-skills; root SKILL.md routes to them
skills/pixel-capi/scripts/  pixel and CAPI tools (share scripts/lib via _common.sh)
evals/                      run.py, PATH shims for curl and meta, Graph fixtures
```

Reads go through Graph (`mk_graph_request`). Writes go only through `propose`/`apply`, which execute the official Meta Ads CLI. Config and state live in `$META_KIT_HOME` (default `~/.config/meta-ads-kit`), never in the install dir.

## Non-negotiable spend gates

- No code path changes a live account except `apply`, which requires `META_KIT_MODE=live-approved`, `META_KIT_APPROVAL_ID`, a matching `--confirm <plan_hash>`, an unexpired, unedited, unapplied proposal for the same account, and no drift since the proposal.
- Creates are PAUSED-only. Deletes are unsupported.
- Budget changes beyond `alerts.max_budget_change_pct` need `--allow-large-change` at propose time.
- Tokens never appear in argv, URLs, snapshots, proposals or logs. Use `Authorization: Bearer` via `curl -K -`.
- `capi-send.sh` refuses live events without `--production --yes`.
- The StealAds script never calls StealAds; paid StealAds calls are agent-side and need the user's yes.

Any change that weakens one of these needs an eval proving the new boundary.

## Testing rules

- Every live path is tested through `evals/shims/curl` and `evals/shims/meta`, which serve fixtures and exit non-zero on any unmocked request. Never call a real API from tests.
- No real tokens, account ids or local paths in fixtures. Use `eval-token-not-real`, `act_123`, synthetic ids.
- Keep bash 3.2 compatible (macOS): no `${x,,}`, `declare -A`, `mapfile`; guard empty arrays.
- Output changes must update goldens in the same commit (`./scripts/build-goldens.sh`).
