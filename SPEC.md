# Meta Ads Kit: System Spec

**Created:** 2026-02-23
**Updated:** 2026-12-07 (v2.0.0)
**Owner:** @themattberman

## Overview

An agent skill (SKILL.md) that replaces daily Ads Manager sessions with a briefing (the 5 daily questions) and turns findings into changes the user explicitly approves.

Target users: founders running their own Meta ads, small teams without a media buyer, agency operators with several accounts.

## Architecture

```text
Agent (Claude Code, Codex, any SKILL.md agent)
   │  reads SKILL.md → skills/<name>/SKILL.md
   ▼
"$KIT/run.sh" <command>
   ▼
scripts/meta-kit.sh            global options, commands, report rendering (jq)
   ├─ scripts/lib/config.sh    env + config resolution, modes, thresholds, currency, time
   ├─ scripts/lib/live-adapter.sh  Graph reads → meta-ads-kit/insights@2
   │     └─ scripts/lib/graph.sh   mk_graph_request: header auth, pagination cap, error mapping
   ├─ scripts/lib/meta-cli.sh  mock fixtures, snapshots, doctor, meta CLI resolution
   ├─ scripts/lib/analysis.jq  bleeders, winners, fatigue, efficiency, pacing, refresh_needed
   └─ scripts/lib/safety.sh    propose / apply / audit (the only mutation path)
          └─ official Meta Ads CLI (`meta`, meta-ads 1.3.1) executes approved changes
scripts/stealads-handoff.sh    local handoff file for the StealAds skill (no network of its own)
skills/pixel-capi/scripts/     pixel + CAPI tools on the same config and Graph seam
```

- **Read backend:** Graph API directly (`/insights` at campaign and ad level, daily series, today's spend; campaigns, ad sets and active ad counts). The official CLI's `insights get` is account-level only, so it can't produce per-ad rows.
- **Mutation executor:** the official Meta Ads CLI, run only by `apply`.
- **Graph version:** `META_GRAPH_API_VERSION` (default `v27.0`), `META_GRAPH_API_BASE` (default `https://graph.facebook.com`). `doctor` warns within 60 days of a known sunset.
- **Config and state** live in `$META_KIT_HOME` (default `~/.config/meta-ads-kit`), never in the install dir.

## Modes

| Mode | Reads | Proposals | Apply |
|---|---|---|---|
| `mock` (default) | fixtures | yes (fixture state) | no |
| `read-only` | Graph | yes (+ Graph `validate_only`) | no |
| `live-approved` | Graph | yes | yes, with `META_KIT_APPROVAL_ID` and `--confirm <plan_hash>` |

## Commands

Reports: `daily-check`, `overview`, `campaigns [--status]`, `bleeders`, `winners [--limit]`, `fatigue`, `efficiency`, `recommend`, `pacing`, `creative-copy --ad-ids`, `bundle`. Global options anywhere: `--account`, `--preset`, `--output text|json`, `--config`.

Changes: `propose <pause|resume|set-daily-budget|create-ad|swap-creative>` and `apply --proposal <file> --confirm <plan_hash>`.

Setup: `init`, `doctor [--online]`. Handoff: `stealads-handoff [--preset] [--from-snapshot] [--output json]`.

## Analysis rules

Thresholds come from `ad-config.json` (`alerts.*`, `benchmarks.*`).

- **Bleeder:** spend ≥ `bleeder_spend_threshold` and any of CTR < `bleeder_ctr_threshold`, frequency > `bleeder_frequency_threshold`, CPA > 1.5 × `target_cpa` (with conversions), CPC > `max_cpc`.
- **Winner:** spend ≥ the same floor, CTR ≥ `min_ctr`, frequency ≤ `max_frequency`, not a bleeder.
- **Fatigue:** per ad, peak-to-latest CTR drop and first-to-last CPC rise over the daily series. FATIGUED needs ≥ 3 days and drop ≥ `fatigue_ctr_drop_pct`; then HIGH_FREQUENCY, CPC_RISING (≥ `fatigue_cpc_rise_pct`), LOW_DATA, OK.
- **Pacing:** today's spend vs the sum of active daily budgets (campaign CBO or ad set ABO); ±`spend_pace_alert_pct`. Lifetime budgets are reported separately.
- **Efficiency:** ROAS if any campaign has value for `conversion_event`, else CPA, else CTR/CPC.
- **Currency:** budgets from Graph are in minor units except zero-decimal currencies (JPY, KRW, …).

## Proposal / apply contract (`meta-ads-kit/proposal@1`)

A proposal records `account_id`, `action`, `target` (type, id, name, current state), `change`, `spend_impact`, `commands` (one argv per step; create-ad has two, with a `{creative_id}` placeholder), `validate_only` result, notes, `created_at`, `expires_at` (30 minutes), and `plan_hash` (first 12 hex of the SHA-256 of the canonical proposal body).

`apply` requires `live-approved`, `META_KIT_APPROVAL_ID`, a matching `--confirm`, an unedited, unexpired, not-yet-applied proposal for the same account, a successful `validate_only` where the object exists, and no drift between the recorded and current state (or image hash for create-ad). It writes an `.applied` marker and one JSONL line to `audit.log`.

Guards: creates are PAUSED only; deletes unsupported; budget changes beyond `max_budget_change_pct` (default 50) or above `max_daily_budget` need `--allow-large-change` at propose time, after the user confirms that size of change.

## Secrets

- Tokens are sent with `curl -K -` (`Authorization: Bearer`), never in argv or URLs. `paging.next` URLs are stripped of `access_token` before reuse.
- Snapshots, proposals, audit lines and the StealAds handoff never contain the token.
- `.env` parsing rejects invalid keys and never overrides variables already set.

## Verification

```bash
./evals/run.py                       # offline suite; curl and meta are PATH shims that fail on unmocked calls
./scripts/build-goldens.sh --check
```

CI (`.github/workflows/evals.yml`) runs the suite, shellcheck and the goldens check on Linux and macOS.

## Out of scope

Campaign/ad set creation, targeting edits, deletes, catalogs, Google Ads, scheduling/notifications (use the agent's scheduler), calling Meta Ads MCP or StealAds from scripts.
