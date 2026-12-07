---
name: budget-optimizer
description: "Rank Meta campaigns by efficiency (ROAS, CPA, or CTR/CPC), check spend pacing, and recommend budget shifts from weak to strong campaigns. Use when the user asks where their ad money works best, whether they are over- or underspending, or how to shift budget. Recommendations only; any budget change is a proposal the user must explicitly approve before apply, and changes over ±50% (configurable) need explicit confirmation."
compatibility: "Part of meta-ads-kit. Requires bash, jq and curl; live reads need ACCESS_TOKEN and AD_ACCOUNT_ID."
---

# Budget Optimizer

`KIT` is the meta-ads-kit root. Most accounts spread budget evenly when performance isn't even close to even. This skill finds where money works hardest.

```bash
"$KIT/run.sh" efficiency [--preset last_14d]   # campaigns ranked by efficiency
"$KIT/run.sh" recommend  [--preset last_14d]   # increase / decrease candidates
"$KIT/run.sh" pacing                           # today vs daily budgets
```

## How ranking works

The basis is chosen per run, and the report says which one it used:

1. **ROAS** if any campaign has purchase value for `benchmarks.conversion_event`.
2. **CPA** (lower is better) if there are conversions but no value.
3. **CTR/CPC** otherwise; tell the user this is a proxy, not a business result.

`recommend` names the top campaign as the increase candidate and the bottom one as the decrease candidate. It never changes anything.

Pacing compares today's spend to the sum of active daily budgets; outside ±`alerts.spend_pace_alert_pct` (default 15%) is flagged. Lifetime budgets are listed separately.

## Making a budget change

1. Show the current vs proposed daily budget and the reasoning (the efficiency numbers).
2. Propose it:
   ```bash
   "$KIT/run.sh" propose set-daily-budget --campaign-id <id> --daily-budget 180
   "$KIT/run.sh" propose set-daily-budget --adset-id <id> --daily-budget 60
   ```
   Amounts are in the account currency (major units, e.g. dollars). Budgets live on the campaign (CBO) or the ad set (ABO); pass the id of whichever holds the daily budget.
3. If the change is beyond ±`alerts.max_budget_change_pct` (default 50%) the proposal is refused unless you add `--allow-large-change`. Only add it when the user asked for that size of change, and tell them it is a large change before they approve. A new budget above `alerts.max_daily_budget` (if set) needs the same explicit confirmation.
4. Wait for the user's explicit yes, then apply as described in the root `SKILL.md`.

Prefer gradual moves (20-30%) on campaigns still in learning. If `workspace/brand/learnings.md` exists, log approved changes and their outcome there.
