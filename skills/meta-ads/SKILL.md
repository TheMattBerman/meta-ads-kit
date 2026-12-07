---
name: meta-ads
description: "Meta ads reporting: the 5 daily questions, overview, campaigns, bleeders, winners, fatigue and pacing from the user's ad account. Use when the user asks how their Meta/Facebook/Instagram ads are doing, what is wasting money, or what to scale. Read-only; any pause, resume or budget change goes through the kit's propose -> explicit yes -> apply path."
compatibility: "Part of meta-ads-kit. Requires bash, jq and curl; live reads need ACCESS_TOKEN and AD_ACCOUNT_ID (ads_read)."
---

# Meta Ads: daily reporting

`KIT` is the meta-ads-kit root (two directories above this file). Run everything as `"$KIT/run.sh" ...`.

The thesis: most ad management is pattern recognition. Spend drifting, CTR decaying, CPA spiking, winners emerging, losers bleeding. The kit spots the patterns; the user makes the calls.

## First run

```bash
"$KIT/run.sh" doctor                         # mode, config paths, token present/missing, Graph version
META_KIT_MODE=mock "$KIT/run.sh" daily-check  # works with no credentials
```

If `doctor` says the token or account is missing, offer mock mode or walk the user through `SETUP.md` (`"$KIT/run.sh" init` creates `~/.config/meta-ads-kit/.env`).

## Reports

| Ask | Command |
|---|---|
| "Daily ads check", "the 5 questions" | `"$KIT/run.sh" daily-check` |
| Overview for a window | `"$KIT/run.sh" overview --preset last_30d` |
| Active campaigns | `"$KIT/run.sh" campaigns --status ACTIVE` |
| Ads wasting money | `"$KIT/run.sh" bleeders` |
| Ads to scale | `"$KIT/run.sh" winners [--limit 5]` |
| Creative fatigue | `"$KIT/run.sh" fatigue` |
| On pace today? | `"$KIT/run.sh" pacing` |

Presets: `today`, `yesterday`, `last_3d`, `last_7d` (default), `last_14d`, `last_30d`, `last_90d`, `this_month`, `last_month`. Pacing always uses today. Add `--output json` to get the computed rows.

What the reports mean (thresholds come from `ad-config.json`; defaults shown):

- **Bleeder:** spend ≥ `alerts.bleeder_spend_threshold` (10) and at least one of: CTR < `bleeder_ctr_threshold` (1.0%), frequency > `bleeder_frequency_threshold` (3.5), CPA > 1.5 × `benchmarks.target_cpa` (only when there are conversions), CPC > `benchmarks.max_cpc`.
- **Winner:** spend ≥ the bleeder spend floor, CTR ≥ `benchmarks.min_ctr`, frequency ≤ `benchmarks.max_frequency`, and not a bleeder. Sorted by CTR, then CPC.
- **Pacing:** today's spend vs the sum of active daily budgets. Outside ±`alerts.spend_pace_alert_pct` (15%) is OVERSPENDING or UNDERSPENDING. Lifetime-budget campaigns are listed separately, not in the daily target.
- **CPA/ROAS** use `benchmarks.conversion_event` (default `offsite_conversion.fb_pixel_purchase`).
- Money is shown in the account currency; zero-decimal currencies (JPY, KRW, ...) are not divided by 100.

If a report prints `(truncated ...)`, the account had more pages than `META_KIT_MAX_PAGES`; say so. If a command fails with `Graph <code>`, relay the message and hint, and don't guess numbers.

## Running the daily check with the user

Frame the answer around the five questions, with numbers, not vibes:

1. **On track?** Pacing status and the deviation.
2. **What's running?** Active campaigns; flag anything that looks wrong.
3. **Performance?** Campaign spend, CTR, CPC, and CPA/ROAS when conversions exist.
4. **Winners and bleeders.** Top winners and every bleeder, with the reason codes.
5. **Fatigue.** Ads marked FATIGUED, HIGH_FREQUENCY or CPC_RISING.

Then recommend. If the report ends with `Creative refresh suggested: N ads`, offer the StealAds handoff (`skills/stealads-handoff/SKILL.md`); it is optional and needs the StealAds connector.

## Acting on findings

Pausing a bleeder, resuming an ad or changing a budget changes spend. Use the kit's gated path (full rules in the root `SKILL.md`):

```bash
"$KIT/run.sh" propose pause --ad-id <id>
"$KIT/run.sh" propose resume --adset-id <id>
"$KIT/run.sh" propose set-daily-budget --campaign-id <id> --daily-budget 120
```

Show the proposal (object, current state, change, spend impact, `plan_hash`), wait for the user's explicit yes, then:

```bash
META_KIT_MODE=live-approved META_KIT_APPROVAL_ID="<who approved>" \
  "$KIT/run.sh" apply --proposal <file> --confirm <plan_hash>
```

Never apply without that yes. Deletes are not supported.

## Ad-hoc questions

For breakdowns the kit doesn't render (age, gender, placement), use the official CLI read commands once the user has it configured, e.g. `meta --output json --no-input ads insights get --breakdown age --fields spend,impressions,ctr,cpc`, or a read-only tool from an attached Meta Ads MCP connector.

## Brand context

If `workspace/brand/` exists in the user's project, `stack.md` (account, target CPA/ROAS) and `learnings.md` (past patterns) sharpen the read; append new findings to `learnings.md`. Otherwise ask inline.
