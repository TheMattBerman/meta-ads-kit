# Meta Ads Kit

An open-source AI ad manager that replaces 20 minutes of Ads Manager clicking with a 2-minute summary over coffee. It's an agent skill: install it into Claude Code, Codex, or any agent that reads `SKILL.md`, and ask "How are my Meta ads doing?"

**Monitor → Detect fatigue → Find winners → Shift budget → Fresh creative → Upload (PAUSED) → Repeat**

- **Morning briefing**: spend pacing, active campaigns, performance by campaign
- **Bleeders**: ads spending money with low CTR, high frequency, or high CPA
- **Winners**: ads ready to scale (bleeders excluded)
- **Fatigue**: peak-to-latest CTR drop, CPC rise, frequency
- **Budget shifts**: efficiency ranking by ROAS, CPA, or CTR/CPC
- **Ad copy**: written for each image, informed by the copy of your current winners
- **New ads**: created PAUSED, only after you approve the exact proposal
- **Pixel + CAPI**: audit, real Event Match Quality, setup code for 7 platforms, test events
- **Fresh creative (optional)**: hand fatigued ads to StealAds for new image ads

Reports are read-only. Nothing that touches spend happens without your explicit yes.

---

## Why this exists

I've spent 20 years in marketing. Scaled Fireball Whisky from one state to a billion-dollar global brand. Ran campaigns for Heineken, Hennessy, Buffalo Trace. Now I run [Emerald Digital](https://emerald.digital), an AI-first marketing agency.

Here's what I learned: 90% of ad management is pattern recognition. Spend trending up or down. CTR declining (creative fatigue). CPA spiking (audience exhaustion). Winners emerging. Losers bleeding.

You don't need to stare at Ads Manager to spot these patterns. An AI agent can do it and tell you what matters.

---

## Install (Claude Code / Codex / any SKILL.md agent)

```bash
git clone https://github.com/themattberman/meta-ads-kit.git
cd meta-ads-kit
./install.sh                 # installs to ~/.claude/skills/meta-ads-kit
./install.sh --codex         # also installs to ${CODEX_HOME:-~/.codex}/skills/meta-ads-kit
./install.sh --target DIR    # any other skills directory
./install.sh --dry-run       # show what would be copied (secrets and local state never are)
```

Requirements: bash 3.2+ (macOS default is fine), `jq` 1.6+, `curl`. Applying approved changes also needs Meta's official Ads CLI (`pip install meta-ads==1.3.1`, or `uvx` installed so the kit can run it on demand).

Uninstall with `./uninstall.sh` (your config is kept).

## Quick start (mock mode, no credentials)

```bash
KIT=~/.claude/skills/meta-ads-kit
"$KIT/run.sh" init                              # creates ~/.config/meta-ads-kit/.env and ad-config.json
META_KIT_MODE=mock "$KIT/run.sh" doctor
META_KIT_MODE=mock "$KIT/run.sh" daily-check
```

Or ask your agent: "Run a mock daily ads check."

## Read-only setup (your real account)

1. In Meta Business Settings, create a **system user**, give it access to your ad account, and generate a token with `ads_read`. Add `ads_management` only if you want the agent to apply changes you approve.
2. Put it in `~/.config/meta-ads-kit/.env`:
   ```bash
   ACCESS_TOKEN=...            # never commit this; the kit sends it in a header, never in a URL
   AD_ACCOUNT_ID=act_123456789
   META_KIT_MODE=read-only
   ```
3. Check: `"$KIT/run.sh" doctor --online`, then `"$KIT/run.sh" daily-check`.

Details, multi-client setups and troubleshooting by Graph error code: [SETUP.md](SETUP.md).

---

## The 5 daily questions

| # | Question | What it tells you |
|---|---|---|
| 1 | Am I on track? | Today's spend vs. daily budgets |
| 2 | What's running? | Active campaigns at a glance |
| 3 | How's performance? | Spend, CTR, CPC, CPA/ROAS by campaign |
| 4 | Who's winning/losing? | Winners to scale, bleeders to pause |
| 5 | Any fatigue? | CTR drop from peak, CPC rise, frequency |

```bash
"$KIT/run.sh" daily-check
"$KIT/run.sh" overview --preset last_30d
"$KIT/run.sh" bleeders | winners | fatigue | pacing | efficiency | recommend
```

Add `--output json` for computed rows. Thresholds live in `ad-config.json` (bleeder CTR/frequency/spend, fatigue %, pacing %, target CPA/ROAS, conversion event).

## How the agent asks before touching spend

Every change (pause, resume, daily budget, new ad, creative swap) is a two-step, auditable action:

```bash
"$KIT/run.sh" propose pause --ad-id 3303003
# -> writes a proposal (current state, change, spend impact, 30-minute expiry) and prints plan_hash a1b2c3d4e5f6
```

The agent shows you the proposal and waits for your explicit yes. Then:

```bash
META_KIT_MODE=live-approved META_KIT_APPROVAL_ID="matt, slack 9:02" \
  "$KIT/run.sh" apply --proposal <file> --confirm a1b2c3d4e5f6
```

`apply` re-reads the object and refuses if anything changed, if the proposal expired, was edited, was already applied, or is for another account. New ads are always PAUSED. Budget changes over ±50% (configurable) need an explicit large-change confirmation. Deletes aren't supported. Every apply writes one line to `~/.config/meta-ads-kit/local/audit.log`.

---

## Skills

| Skill | What it does |
|---|---|
| `meta-ads` | Daily check, overview, campaigns, bleeders, winners, pacing |
| `ad-creative-monitor` | Creative fatigue from the daily series |
| `budget-optimizer` | Efficiency ranking and budget-shift proposals |
| `ad-copy-generator` | Copy matched to each image, informed by your winners' copy |
| `ad-upload` | New PAUSED ads and creative swaps through propose/apply |
| `pixel-capi` | Pixel + CAPI audit, real EMQ (Dataset Quality API), setup code for Next.js, Shopify, WordPress, Webflow, GHL, ClickFunnels, custom |
| `stealads-handoff` | Fresh creative and competitor research through StealAds (optional) |

The root `SKILL.md` routes between them.

```
┌──────────────┐   ┌──────────────┐   ┌──────────────┐   ┌──────────────┐   ┌──────────────┐
│ Daily check  │──▶│  Patterns &  │──▶│   Budget     │──▶│ Fresh copy & │──▶│   Upload     │
│ (5 questions)│   │   fatigue    │   │  optimizer   │   │  creative    │   │  (PAUSED)    │
└──────────────┘   └──────────────┘   └──────────────┘   └──────────────┘   └──────────────┘
 Spend pacing       Bleeders           Propose shifts     Copy per image     Propose, you
 Active campaigns   Winners            You approve        StealAds images    approve, apply
 Campaign metrics   Fatigue                                (optional)         Review link
```

## Optional connectors

**Meta Ads MCP.** If your agent has Meta's official Ads MCP server attached (`https://mcp.facebook.com/ads`) or another Meta Ads MCP, the agent may use its read-only tools for ad-hoc questions. Anything that creates, updates, uploads, or changes status or budget follows the same rule as above: shown first, done only after your explicit yes.

**StealAds.** See below.

## Fresh creative with StealAds (optional)

When the daily check ends with `Creative refresh suggested: N ads`, run:

```bash
"$KIT/run.sh" stealads-handoff
```

It writes a local handoff file (the ads that need new creative and why, what your winners have in common, your competitors and category keywords from `ad-config.json`). The script makes no network calls of its own and spends nothing. If your agent has the [StealAds](https://stealads.ai) connector, the `stealads-handoff` skill then researches what competitors are running and makes new image ads for your brand. It always shows a free cost preview and waits for your yes before spending credits. The new images come back to your project, get copy from `ad-copy-generator`, and go to Meta as PAUSED ads through a separate proposal you approve.

The kit works fully without StealAds.

## Scheduling

Use your agent's scheduler ("run my daily ads check every morning at 8 and send me the summary"). The kit itself doesn't schedule or send messages.

---

## Configuration

`ad-config.json` (in `~/.config/meta-ads-kit/`, created by `init`):

```json
{
  "account": { "id": "act_123456789", "name": "My Brand" },
  "benchmarks": {
    "target_cpa": 25.00, "target_roas": 3.0, "max_frequency": 3.5, "min_ctr": 1.0, "max_cpc": 2.50,
    "conversion_event": "offsite_conversion.fb_pixel_purchase"
  },
  "alerts": {
    "bleeder_ctr_threshold": 1.0, "bleeder_frequency_threshold": 3.5, "bleeder_spend_threshold": 10,
    "fatigue_ctr_drop_pct": 20, "fatigue_cpc_rise_pct": 15, "spend_pace_alert_pct": 15,
    "max_budget_change_pct": 50, "max_daily_budget": null
  },
  "reporting": { "default_preset": "last_7d", "timezone": "America/New_York" },
  "stealads": { "brand_id": null, "brand_name": null, "competitors": [], "category_keywords": [], "default_size": "4:5", "max_refresh_ads": 5 }
}
```

## Cost

| Tool | Monthly cost |
|---|---|
| Meta Ads Kit | Free (MIT) |
| Meta Graph / Marketing API and official Ads CLI | Free (your own ad account) |
| StealAds (optional) | Per StealAds plan; every paid action is previewed first |
| **Total** | **$0/mo** without StealAds |

Your Meta ad spend is separate. This kit just helps you manage it smarter.

---

## Project structure

```
meta-ads-kit/
├── SKILL.md               # Root skill: routing, modes, propose/apply rules
├── AGENTS.md              # Agent instructions (any agent)
├── CLAUDE.md              # Contributor guide
├── SOUL.md                # Persona
├── README.md / SETUP.md / SPEC.md
├── run.sh                 # Command router
├── install.sh / uninstall.sh / VERSION
├── .env.example / ad-config.example.json
├── scripts/
│   ├── meta-kit.sh        # Commands and report rendering
│   ├── stealads-handoff.sh
│   ├── build-goldens.sh
│   ├── lib/               # config, graph, live-adapter, meta-cli, safety, analysis.jq
│   ├── fixtures/          # Mock-mode data
│   └── test/              # Live adapter transform tests
├── skills/
│   ├── meta-ads/  ad-creative-monitor/  budget-optimizer/
│   ├── ad-copy-generator/  ad-upload/  stealads-handoff/
│   └── pixel-capi/        # scripts/ (audit, setup, test, send, EMQ) + references/
├── references/stealads-handoff.md
├── docs/meta-api-notes.md # Graph versions, CLI flags, API facts (dated)
├── examples/              # create-ad payload, goldens
└── evals/                 # Offline eval suite: ./evals/run.py
```

## Contributing

PRs welcome. Run `./evals/run.py` (offline, no credentials) before opening one; see `CLAUDE.md`.

Ideas:

- Google Ads support via a separate adapter
- Creative performance dashboards
- Automated A/B test analysis
- Multi-account agency mode

---

MIT License. Use it, fork it, build on it.

Built by [Matt Berman](https://twitter.com/themattberman).

- Twitter/X: [@themattberman](https://twitter.com/themattberman)
- Newsletter: [Big Players](https://bigplayers.co)
- Agency: [Emerald Digital](https://emerald.digital)

Stop babysitting Ads Manager. Let your AI copilot do the watching.
