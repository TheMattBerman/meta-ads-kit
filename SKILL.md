---
name: meta-ads-kit
description: "Daily Meta (Facebook/Instagram) ads operator: the 5 daily questions, bleeders, winners, creative fatigue, budget pacing, ad copy, PAUSED ad creation, and Pixel/CAPI setup. Use when the user asks how their Meta ads are doing, what to pause or scale, whether creative is fatigued, or wants to launch or fix ads or tracking. Reports are read-only. Any change to a live account (pause, resume, budget, new ad, creative swap) goes through propose -> explicit user yes -> apply, and new ads are always created PAUSED."
compatibility: "Requires bash (3.2+), jq 1.6+ and curl. python3 only for the eval suite. Live reads need ACCESS_TOKEN + AD_ACCOUNT_ID (ads_read); applying changes also needs ads_management and the official Meta Ads CLI (`meta`, or uvx meta-ads==1.3.1)."
---

# Meta Ads Kit

The kit answers five questions every morning and turns the answers into decisions the user approves:

1. Am I on track? (pacing)
2. What's running? (campaigns)
3. How's performance? (campaign metrics)
4. Who's winning and who's bleeding? (ad level)
5. Any creative fatigue? (daily CTR/CPC/frequency series)

## Where the kit lives

`KIT` is the directory that contains this `SKILL.md` (for example `~/.claude/skills/meta-ads-kit`). Set it once:

```bash
KIT="<directory of this SKILL.md>"
```

Run every command as `"$KIT/run.sh" <command>`, never as a path relative to the current directory. The user's project is usually the CWD, not the kit.

Config and state never live inside the kit: `.env` and `ad-config.json` are in `$META_KIT_HOME` (default `~/.config/meta-ads-kit`), and outputs, proposals, `audit.log` and StealAds handoffs are in `$META_KIT_HOME/local`. `"$KIT/run.sh" doctor` prints the exact paths in use.

## Modes

| Mode | What it does |
|---|---|
| `mock` | Fixture data, no network, no credentials. Use for demos and first runs. |
| `read-only` | Graph API reads with the user's token. Can write proposals, can't change anything. |
| `live-approved` | Like read-only, plus `apply` of a proposal the user approved. |

Mode comes from `META_KIT_MODE` (command line beats `.env`). If credentials are missing, say so and offer mock mode.

## Routing

| User intent | Do this |
|---|---|
| "How are my ads?", daily check, the 5 questions | `"$KIT/run.sh" daily-check`; details in `skills/meta-ads/SKILL.md` |
| Overview, campaigns, bleeders, winners, pacing | `skills/meta-ads/SKILL.md` |
| Creative fatigue, "which ads are stale?" | `skills/ad-creative-monitor/SKILL.md` |
| Where is money working, budget shifts | `skills/budget-optimizer/SKILL.md` |
| Write ad copy from what's winning | `skills/ad-copy-generator/SKILL.md` |
| Launch a new ad, swap a creative | `skills/ad-upload/SKILL.md` |
| Fresh creative for fatigued/bleeding ads, competitor ads | `skills/stealads-handoff/SKILL.md` (needs the StealAds connector) |
| Pixel, Conversions API, EMQ, event tracking | `skills/pixel-capi/SKILL.md` |
| Setup or auth problems | `"$KIT/run.sh" doctor`, then `SETUP.md` |

Add `--output json` when you need computed rows instead of the text report, and `--preset last_30d` (etc.) for another window. Live JSON for one run: `"$KIT/run.sh" bundle`.

## Changing anything: propose, explicit yes, apply

Reports never change the account. Every change follows this path, with no exceptions:

1. **Propose.** `"$KIT/run.sh" propose <pause|resume|set-daily-budget|create-ad|swap-creative> ...` writes a proposal file and prints a 12-character `plan_hash`. It reads current state and runs Meta's `validate_only` check; it never changes Meta.
2. **Show it.** Tell the user, in plain words: the object, current state, the change, the spend impact, and anything flagged (large budget change, v27 defaults for new ads). Include the `plan_hash`.
3. **Wait for an explicit yes** in this conversation that refers to this proposal. Silence, "sounds good" to a different question, or approval of an earlier proposal is not a yes.
4. **Apply.** `META_KIT_MODE=live-approved META_KIT_APPROVAL_ID=<short note of who approved> "$KIT/run.sh" apply --proposal <file> --confirm <plan_hash>`. It re-reads the object and refuses if anything changed, if the proposal expired (30 minutes), was edited, was already applied, or belongs to another account.
5. Report the result and the Ads Manager link printed by `apply`.

Rules:

- Never run `apply`, or set `META_KIT_MODE=live-approved`, on your own initiative.
- Budget changes beyond the configured limit (default ±50%) need `--allow-large-change` on the proposal, and you must call that out to the user before they approve.
- New ads are created PAUSED. Activating one is a separate `resume` proposal.
- Deletes are not supported. Pause instead.
- Never print, echo or pass the access token on a command line; the kit sends it in a header.

## Meta Ads MCP (optional)

If a Meta Ads MCP connector is attached (Meta's official server is `https://mcp.facebook.com/ads`; third-party servers name their tools differently), you may use its **read-only** tools (`get_*`, `list_*`, `search_*`, insights, estimates) for ad-hoc questions the kit doesn't cover.

Treat any tool whose name contains `create`, `update`, `upload`, `delete`, `pause`, `resume`, `duplicate`, `publish`, `status` or `budget` as a write. Writes follow the same rule as above: show the exact change, get an explicit yes for that change, then call it once. Never call a write tool on your own initiative, and prefer the kit's `propose`/`apply` path, which keeps an audit log.

## Brand context

If `workspace/brand/` exists in the user's project, read `stack.md`, `audience.md`, `creative-kit.md` and `learnings.md` there when they help. Otherwise ask inline for what you need (target CPA, offer, audience). Append durable findings to `workspace/brand/learnings.md` only if that folder exists.

## Scheduling

The kit doesn't schedule anything. For a daily check, use your agent's scheduler to run `"$KIT/run.sh" daily-check` and send the summary.
