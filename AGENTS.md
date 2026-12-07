# AGENTS.md: Meta Ads Kit

Instructions for any agent (Claude Code, Codex, or another SKILL.md-aware agent) using this kit. The entry point is the root `SKILL.md`; this file is the short version.

## First run

1. Read `SKILL.md` (routing, modes, the propose/apply rule) and `SOUL.md` (voice).
2. `KIT` = the directory containing `SKILL.md`. Run every command as `"$KIT/run.sh" <command>`.
3. `"$KIT/run.sh" doctor` shows mode, config paths, Graph version and whether a token is present.
4. No credentials yet? `META_KIT_MODE=mock "$KIT/run.sh" daily-check` works offline.

## Skills

| Skill | Purpose |
|---|---|
| `skills/meta-ads` | Reporting: daily check, overview, campaigns, bleeders, winners, pacing |
| `skills/ad-creative-monitor` | Creative fatigue from the daily CTR/CPC/frequency series |
| `skills/budget-optimizer` | Efficiency ranking, pacing, budget-shift proposals |
| `skills/ad-copy-generator` | Copy matched to each image, informed by current winners |
| `skills/ad-upload` | New PAUSED ads and creative swaps via propose/apply |
| `skills/pixel-capi` | Pixel + Conversions API audit, real EMQ, setup code, test events |
| `skills/stealads-handoff` | Fresh creative and rival research via the optional StealAds connector |

## Daily check

```
1. "$KIT/run.sh" daily-check
2. Answer the 5 questions with numbers: pacing, what's running, performance, winners/bleeders, fatigue
3. Recommend actions with the reasoning
4. If it ends with "Creative refresh suggested", offer the StealAds handoff
5. Change nothing until the user approves a specific proposal
```

## Approval gates

Run freely: reports, `bundle`, `creative-copy`, `doctor`, `propose`, `stealads-handoff`, pixel audits and EMQ checks, CAPI test events (they carry a test code).

Only after the user's explicit yes to that specific item:

- `apply` of any proposal (pause, resume, budget, create-ad, swap-creative), with `META_KIT_MODE=live-approved` and `META_KIT_APPROVAL_ID`
- any write tool on an attached Meta Ads MCP connector
- `capi-send.sh --production --yes` (a live conversion event)
- any StealAds call that spends credits (`confirm: true`), or that changes the StealAds account (tracking, brand creation, primary image)

Approval for one system never covers another: a StealAds yes is not a Meta yes.

## Where things live

| Data | Location |
|---|---|
| Secrets and config | `~/.config/meta-ads-kit/.env`, `~/.config/meta-ads-kit/ad-config.json` (or `$META_KIT_HOME`) |
| Snapshots, proposals, audit log, StealAds handoffs | `~/.config/meta-ads-kit/local/` (or `$META_KIT_STATE_DIR`) |
| Brand context and learnings | `workspace/brand/` in the user's project, if it exists |
| Fresh creative from StealAds | `workspace/campaigns/creative-refresh-<date>/stealads/` in the user's project |

## Errors

| Symptom | Action |
|---|---|
| `access_token=missing` in doctor | Walk through `SETUP.md` (`"$KIT/run.sh" init`, system user token) or use mock mode |
| `Graph 190` | Token expired or revoked; generate a new one |
| `Graph 200` / `Graph 10` | Missing permission: `ads_read` for reports, `ads_management` for apply |
| `Graph 17`, `80004`, `613` | Rate limited; wait a few minutes, then retry |
| `(truncated ...)` banner | More pages than `META_KIT_MAX_PAGES`; say the numbers are partial |
| `meta` CLI missing at apply | `pip install meta-ads==1.3.1`, or the kit falls back to `uvx` if installed |

## Never

- print or pass the access token on a command line or in a URL
- run `apply` on your own initiative, or reuse an old approval
- create an ad that isn't PAUSED, or delete anything
