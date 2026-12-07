# Meta Ads Kit: Setup Guide

Start in mock mode, then read-only, then (only if you want the agent to apply approved changes) live-approved.

`KIT` below is where the kit is installed, e.g. `~/.claude/skills/meta-ads-kit`, or your clone.

---

## Step 1: Install

```bash
git clone https://github.com/themattberman/meta-ads-kit.git
cd meta-ads-kit
./install.sh                # or --codex, or --target DIR; --dry-run to preview
KIT=~/.claude/skills/meta-ads-kit
```

Needs bash 3.2+, `jq` 1.6+ and `curl`. The installer never copies `.env`, `ad-config.json`, `local/`, `workspace/` or other state.

## Step 2: Mock mode

```bash
"$KIT/run.sh" init                          # ~/.config/meta-ads-kit/.env (mode 600) + ad-config.json
META_KIT_MODE=mock "$KIT/run.sh" doctor
META_KIT_MODE=mock "$KIT/run.sh" daily-check
```

Mock mode reads fixtures only. It makes no network calls.

### Where config lives

| What | Default | Override |
|---|---|---|
| Config dir | `${XDG_CONFIG_HOME:-~/.config}/meta-ads-kit` | `META_KIT_HOME` |
| `.env` | first of `$META_KIT_ENV_FILE`, `$META_KIT_HOME/.env`, `<kit>/.env` | `META_KIT_ENV_FILE` |
| `ad-config.json` | first of `--config`, `$META_KIT_CONFIG`, `$META_KIT_HOME/ad-config.json`, `<kit>/ad-config.json`, the example | `--config FILE` |
| Snapshots, proposals, audit log, StealAds handoffs | `$META_KIT_HOME/local` | `META_KIT_STATE_DIR` |

`doctor` prints which files were used. Variables already set in your environment win over `.env`, so `META_KIT_MODE=mock "$KIT/run.sh" ...` always forces mock.

## Step 3: Read-only access

1. Meta Business Settings → Users → **System users** → add one (Admin or Employee).
2. **Assign assets**: your ad account (view performance). Add the Pixel if you'll use `pixel-capi`.
3. **Generate token** with `ads_read` (reports). Add `ads_management` only if you'll apply approved changes or send CAPI events. Creating ads also needs access to the Facebook Page.
4. Edit `~/.config/meta-ads-kit/.env`:
   ```bash
   ACCESS_TOKEN=<system user token>
   AD_ACCOUNT_ID=act_123456789
   META_KIT_MODE=read-only
   # META_GRAPH_API_VERSION=v27.0   # default; doctor warns when a version is near sunset
   ```
5. Check:
   ```bash
   "$KIT/run.sh" doctor --online     # one read of /me and the account
   "$KIT/run.sh" daily-check
   ```

Reports read the Graph API directly with the token in an `Authorization` header (never in a URL or on the command line). Large accounts are paged up to `META_KIT_MAX_PAGES` pages (default 50); beyond that the report says it is truncated. Snapshots are written to `~/.config/meta-ads-kit/local/outputs/<mode>/`.

## Step 4: Benchmarks

Edit `~/.config/meta-ads-kit/ad-config.json`: targets (`target_cpa`, `target_roas`, `min_ctr`, `max_cpc`, `max_frequency`), the conversion event used for CPA/ROAS (`benchmarks.conversion_event`, default `offsite_conversion.fb_pixel_purchase`), alert thresholds (bleeder CTR/frequency/spend, fatigue %, pacing %), the budget guard (`alerts.max_budget_change_pct`, default 50; `alerts.max_daily_budget`), and the optional `stealads` block.

## Step 5 (optional): Applying approved changes

Changes always go propose → your explicit yes → apply (see README). To apply:

1. Token needs `ads_management`.
2. Install Meta's official Ads CLI: `pip install meta-ads==1.3.1` (Python 3.12+), or have `uvx` available and the kit runs `uvx --python 3.12 --from meta-ads==1.3.1 meta` on demand.
3. The agent runs `apply` with `META_KIT_MODE=live-approved` and `META_KIT_APPROVAL_ID=<who approved>` set for that one command. Don't put `live-approved` in `.env`.

New ads are always PAUSED. Deletes aren't supported. Each apply appends to `~/.config/meta-ads-kit/local/audit.log` (no token).

---

## Multi-brand / multi-client

Each command reads `AD_ACCOUNT_ID` and `ACCESS_TOKEN` at call time.

```bash
# A) Same token, different accounts
"$KIT/run.sh" daily-check --account act_1111111111
AD_ACCOUNT_ID=act_2222222222 "$KIT/run.sh" daily-check

# B) Different tokens per client: one env file each (keep them outside any repo, mode 600)
META_KIT_ENV_FILE=~/.config/meta-ads-kit/clienta.env "$KIT/run.sh" daily-check
META_KIT_ENV_FILE=~/.config/meta-ads-kit/clientb.env "$KIT/run.sh" daily-check

# Per-client benchmarks
"$KIT/run.sh" daily-check --config ~/.config/meta-ads-kit/clientb.ad-config.json
```

Proposals record the account they were made for; `apply` refuses to run one against a different account.

---

## Troubleshooting by Graph error

Errors print as `ERROR: Graph <code>/<subcode>: <message> (fbtrace_id …)` plus a hint. Reports stop rather than show partial numbers.

| Code | Meaning | Fix |
|---|---|---|
| 190 | Token invalid or expired (subcode 463 expired, 460 password changed) | Generate a new system user token |
| 200, 10 | Permission missing | `ads_read` for reports; `ads_management` for apply and CAPI; assign the ad account / Pixel / Page to the system user |
| 100 | Invalid parameter or unknown field | Usually a wrong id, or an old Graph version; check `doctor` |
| 803 | Unknown object id | Check `AD_ACCOUNT_ID` starts with `act_` and the system user has the account |
| 17, 4, 613, 80004 | Rate limited | Wait a few minutes; use a shorter preset |
| (message mentions the version) | Graph version no longer available | Set `META_GRAPH_API_VERSION` to a current version (`doctor` shows known sunsets) |
| 368 | Temporarily blocked | Review the account in Ads Manager |

Other problems:

| Problem | Fix |
|---|---|
| `access_token=missing` in doctor | Set `ACCESS_TOKEN` in the `.env` doctor lists, or use `META_KIT_MODE=mock` |
| `meta: command not found` at apply | `pip install meta-ads==1.3.1`, or install `uv` |
| `(truncated at N pages)` | Raise `META_KIT_MAX_PAGES`, or use a shorter preset |
| No data | Confirm campaigns delivered in the selected window |

## Tests

```bash
./evals/run.py                       # full offline suite (no credentials, no network)
./scripts/build-goldens.sh --check   # goldens current
```
