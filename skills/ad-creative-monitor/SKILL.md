---
name: ad-creative-monitor
description: "Detect Meta ad creative fatigue from the daily CTR, CPC and frequency series and say which ads need fresh creative. Use when the user asks whether creative is stale, what to rotate, or why CTR is dropping. Read-only; pausing or swapping an ad goes through the kit's propose -> explicit yes -> apply path."
compatibility: "Part of meta-ads-kit. Requires bash, jq and curl; live reads need ACCESS_TOKEN and AD_ACCOUNT_ID."
---

# Ad Creative Monitor

`KIT` is the meta-ads-kit root. Fatigue rarely announces itself: CTR slides a little each day, frequency creeps, CPC inflates. This skill reads the per-day series and flags ads before the budget burns.

```bash
"$KIT/run.sh" fatigue                      # default window: last_7d, one row per ad per day
"$KIT/run.sh" fatigue --preset last_14d    # longer series
"$KIT/run.sh" fatigue --output json        # computed rows
```

## How an ad is classified

For each ad, the kit sorts the daily rows by date and computes:

- **peak CTR**: the highest daily CTR in the window
- **latest CTR**: the last day's CTR
- **CTR drop %** = (peak − latest) / peak × 100
- **CPC rise %** = (last day's CPC − first day's CPC) / first day's CPC × 100
- **frequency**: the last day's frequency

Then it assigns the first status that matches, in this order (thresholds from `ad-config.json`, defaults shown):

| Status | Rule |
|---|---|
| FATIGUED | at least 3 days of data and CTR drop ≥ `alerts.fatigue_ctr_drop_pct` (20) |
| HIGH_FREQUENCY | frequency > `benchmarks.max_frequency` (3.5) |
| CPC_RISING | at least 3 days of data and CPC rise ≥ `alerts.fatigue_cpc_rise_pct` (15) |
| LOW_DATA | fewer than 3 days of data |
| OK | none of the above |

Rows are listed FATIGUED first, then HIGH_FREQUENCY, CPC_RISING, OK, LOW_DATA; within a status, the biggest CTR drop first.

An ad "needs a refresh" (the count at the end of `daily-check`, and the list in the StealAds handoff) when it is FATIGUED or HIGH_FREQUENCY, or is a bleeder (see `skills/meta-ads/SKILL.md`).

## What to tell the user

- Name each flagged ad, its status and the numbers (peak → latest CTR, drop %, frequency, CPC change).
- LOW_DATA is not a verdict; suggest a longer `--preset`.
- For FATIGUED/HIGH_FREQUENCY ads, the options are: new creative (write copy with `skills/ad-copy-generator/SKILL.md`, source images via `skills/stealads-handoff/SKILL.md`), swap the creative on the ad, or pause it.

## Acting

Swapping or pausing changes delivery, so propose first and wait for an explicit yes (rules in the root `SKILL.md`):

```bash
"$KIT/run.sh" propose swap-creative --ad-id <ad_id> --creative-id <creative_id>
"$KIT/run.sh" propose pause --ad-id <ad_id>
```

A creative swap sends the ad back to review and may reset learning; say so.

If `workspace/brand/learnings.md` exists in the user's project, append creative lifespans and fatigue patterns there.
