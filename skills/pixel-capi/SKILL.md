---
name: pixel-capi
description: "Meta Pixel + Conversions API (CAPI): audit pixels, real Event Match Quality from the Dataset Quality API, platform setup code (Next.js, Shopify, WordPress, Webflow, GHL, ClickFunnels, custom), deduplication, and test events. Use when the user asks about pixel setup, CAPI, EMQ, server-side tracking or double-counted conversions. Audits and EMQ checks are read-only; test events go to Test Events only, and sending a live (production) event requires explicit --production --yes after the user agrees."
compatibility: "Part of meta-ads-kit. Requires bash, jq and curl; needs META_TOKEN or ACCESS_TOKEN with access to the pixel (ads_read for audits, ads_management to send events)."
---

# Pixel + CAPI -- Your Server-Side Signal Stack

The browser pixel alone loses signal: iOS App Tracking Transparency, ad blockers, browser privacy features and short cookie lifetimes all drop events. (Chrome kept third-party cookies, but that doesn't bring back blocked or opted-out browsers.)

The fix is Conversions API (CAPI) -- server-side event sending that runs parallel to the browser pixel, shares event IDs for deduplication, and passes hashed user data that browsers can't block.

This skill audits, sets up, tests, and optimizes your Meta Pixel + CAPI stack. Target: **9.3+ EMQ on Purchase, 8.0+ on Lead**.

`KIT` is the meta-ads-kit root; scripts live in `$KIT/skills/pixel-capi/scripts/`.

**Always read `$KIT/skills/pixel-capi/references/pixel-capi-reference.md` first.** That doc is the full knowledge base. Scripts automate the work; the reference doc explains the why.

---

## Brand Memory Integration

Optional: if `workspace/brand/` exists in the user's project, use it; otherwise ask inline.

| File | What it provides |
|------|-----------------|
| `workspace/brand/stack.md` | Stored pixel ID, ad account ID, platform type |

**Writes:**

| File | What it contains |
|------|-----------------|
| `workspace/brand/stack.md` | Appends pixel ID, EMQ scores, platform config |
| `workspace/brand/learnings.md` | Appends EMQ findings, platform gotchas, fixes applied |

---

## Core Concepts (Read Before Acting)

Before running any script, load `references/pixel-capi-reference.md` for:
- Why pixel + CAPI together is non-negotiable in 2026
- How deduplication works (shared event_id between browser and server)
- EMQ scoring weights (em > ph > fn+ln > fbp/fbc > ip+ua)
- Platform-specific gotchas (Next.js hydration, Shopify checkout limits, etc.)

**Key principle:** Never send PII unhashed. Scripts handle SHA-256 hashing automatically. If implementing manually, normalize (lowercase, trim; digits only for phone and ZIP; no spaces for city) and then SHA-256 (`sha256sum`, or `shasum -a 256` on macOS).

---

## Workflow

### 1. Audit an Existing Pixel

Check what's configured and what's missing, with real EMQ where Meta has it.

```
Run: "$KIT/skills/pixel-capi/scripts/pixel-audit.sh" <account_id_or_pixel_id>
```

If given an ad account ID (e.g., `act_123456`): lists all pixels, audits each.
If given a pixel ID directly: audits that pixel only.

**Output:** Scorecard with pass/fail/warning per check, EMQ per event, and a prioritized fix list. A pixel that fails to load (permissions, wrong id) is reported with Meta's error message and the audit continues with the next pixel.

**EMQ source:** the audit uses Meta's Dataset Quality API (real scores). Only when that has no data does it fall back to an estimate from configured matching fields, labelled "estimated (heuristic)".

### 2. Set Up Pixel + CAPI for a Platform

Get platform-specific installation instructions with code snippets.

```
Run: "$KIT/skills/pixel-capi/scripts/pixel-setup.sh" <platform> <pixel_id>
```

**Supported platforms:**
- `nextjs` -- App Router + Pages Router
- `shopify` -- Native + custom implementation
- `wordpress` -- WooCommerce + standard
- `webflow` -- Custom code embed approach
- `ghl` -- GoHighLevel native pixel + CAPI webhook
- `clickfunnels` -- ClickFunnels 2.0
- `custom` -- Vanilla JS / any platform

Output includes: pixel base code, standard events, advanced matching config, CAPI setup, deduplication implementation, platform-specific gotchas. Snippets use the configured Graph version (`META_GRAPH_API_VERSION`, default v27.0) and send the token in an `Authorization` header, never in the URL. The Next.js `/api/capi` route only accepts same-origin requests, so it can't be used as an open relay.

### 3. Test CAPI is Working

Send test events and verify receipt in Events Manager.

```
Run: "$KIT/skills/pixel-capi/scripts/capi-test.sh" <pixel_id> [test_event_code]
```

Sends a test PageView and a test Purchase, always with a test event code (generated if you don't pass one), so they show in Test Events and don't affect real data. User data is hashed at runtime from documented test values.

After running: **Check Events Manager > Data Sources > [Pixel] > Test Events** to confirm receipt.

### 4. Check and Optimize EMQ

Get a detailed EMQ analysis with prioritized recommendations.

```
Run: "$KIT/skills/pixel-capi/scripts/emq-check.sh" <pixel_id>
```

Reads real EMQ per event from the Dataset Quality API (`dataset_quality`), then lists the matching parameters to add, highest impact first. If Meta has no score yet (no server events, or missing permission), it prints an estimate clearly labelled "estimated (heuristic)".

EMQ targets:
- Purchase: **9.3+** (excellent), 8.0-9.2 (good), 6.0-7.9 (needs work), <6.0 (critical)
- Lead: **8.0+** (excellent), 6.5-7.9 (good), 5.0-6.4 (needs work), <5.0 (critical)

### 5. Send Server-Side Events (Manual / Custom)

Send individual CAPI events with full control over parameters.

```
Run: "$KIT/skills/pixel-capi/scripts/capi-send.sh" <pixel_id> <event_name> [options]

Options:
  --email "user@example.com"
  --phone "15551234567"
  --value 109.97
  --currency USD
  --url "https://site.com/thank-you"
  --event-id "unique_dedup_id"    (auto-generated if omitted)
  --ip "203.0.113.1"
  --ua "Mozilla/5.0..."
  --fbp "fb.1.1234567890.987654321"
  --fbc "fb.1.1234567890.IwAR..."
  --test-code "TEST12345"   (send to Test Events only)
  --dry-run                 (print the payload, send nothing)
  --production --yes        (required to send a LIVE event)
```

PII (email, phone, names, geo) is hashed automatically. Event ID is generated if not provided.

**Live events are gated.** Without `--test-code`, an event lands in the pixel's real data and affects optimization and reporting. The script refuses unless you pass both `--production` and `--yes`, and it names the pixel before sending. Only add them when the user has explicitly agreed to send a real event, for example to backfill a missed purchase. Prefer `--test-code` or `--dry-run` otherwise.

---

## Setup

### Get a META_TOKEN

You need a Meta access token: `ads_read` for audits and EMQ, plus `ads_management` to send events. The scripts accept `META_TOKEN` or `ACCESS_TOKEN` (same token) from the environment or the kit's `.env`.

**Option A -- System User token (recommended for CAPI):**
1. Business Manager > Business Settings > System Users
2. Create system user, assign to pixel with "Analyze" permission
3. Generate token with `ads_management` scope

**Option B -- Ads CLI system user token:**
```bash
export ACCESS_TOKEN="your_system_user_token"
export AD_ACCOUNT_ID="act_123456789"
meta ads dataset list
```

**Store the token** in the kit's `.env` (`"$KIT/run.sh" init` creates `~/.config/meta-ads-kit/.env`). Never commit it, and never paste it into a URL.

### Get Your Pixel ID

Run `"$KIT/skills/pixel-capi/scripts/pixel-audit.sh" act_ACCOUNT_ID`; it lists every pixel on the account with its id and last fired time.

---

## EMQ Quick Reference

| Matching Parameter | Field Key | Weight | Notes |
|-------------------|-----------|--------|-------|
| Email | `em` | Very High | Hash: lowercase, trim, sha256 |
| Phone | `ph` | Very High | Hash: digits only, country code, sha256 |
| First Name | `fn` | Medium | Hash: lowercase, trim, sha256 |
| Last Name | `ln` | Medium | Hash: lowercase, trim, sha256 |
| City | `ct` | Medium-Low | Hash: lowercase, no spaces, sha256 |
| State | `st` | Medium-Low | Hash: 2-letter code, lowercase, sha256 |
| ZIP | `zp` | Medium-Low | Hash: digits only, sha256 |
| Country | `country` | Medium-Low | Hash: 2-letter ISO, lowercase, sha256 |
| Date of Birth | `db` | Low | Hash: YYYYMMDD format, sha256 |
| Gender | `ge` | Low | Hash: m/f, sha256 |
| External ID | `external_id` | Medium | Your CRM user ID, sha256 |
| IP Address | `client_ip_address` | Low-Medium | NOT hashed, pass raw |
| User Agent | `client_user_agent` | Low-Medium | NOT hashed, pass raw |
| FBP Cookie | `fbp` | Medium | NOT hashed, read from _fbp cookie |
| FBC Cookie | `fbc` | Medium | NOT hashed, read from _fbc cookie or fbclid param |

**The 9.3+ formula:** em + ph + fn + ln + fbp + fbc + ip + ua + at least one geo field

---

## Deduplication Pattern

**Critical:** Both pixel and CAPI must fire with the same `event_id` or Meta double-counts the conversion.

```javascript
// Browser pixel
const eventId = 'evt_' + Date.now() + '_' + Math.random().toString(36).substr(2,9);

fbq('track', 'Purchase', {
  value: 109.97,
  currency: 'USD'
}, {
  eventID: eventId  // <-- pass to pixel
});

// Server-side (pass this eventId to your CAPI call)
// Scripts handle this -- just make sure your backend receives it from frontend
```

Without matching event IDs: every conversion counts twice. Ad account thinks you're getting 2x conversions you're not. Ruins optimization.

---

## Platform Quick-Start

| Platform | Pixel | CAPI | Hardest Part |
|----------|-------|------|-------------|
| Next.js | `next/script` + `react-facebook-pixel` | API route `/api/capi` | Hydration -- fire only client-side |
| Shopify | Native pixels (new UI) | Shopify CAPI native OR webhook | Checkout extensibility limits |
| WordPress | Header code or plugin | Custom webhook or plugin | WooCommerce order hooks |
| Webflow | Custom code embed | External webhook (Zapier/n8n) | No server-side access -- use Webhook |
| GHL | Native pixel field | GHL CAPI integration (native) | Attribution window settings |
| ClickFunnels 2.0 | Native pixel field | CF2 CAPI native (beta) | Limited event customization |
| Custom | Direct script tag | Server endpoint (any language) | Full control -- see reference doc |

For platform-specific code: `"$KIT/skills/pixel-capi/scripts/pixel-setup.sh" <platform> <pixel_id>`

---

## Common Fixes by Symptom

**"My EMQ is 4.0"**
- Almost always: email not being passed, or fbc/fbp not captured
- Run `emq-check.sh` for specific gaps
- Add email collection at checkout/lead form and pass hashed to CAPI

**"Events are double-counting"**
- Missing event_id deduplication
- Make sure both pixel and CAPI fire with same event_id
- Check Events Manager > Diagnostics for dedup warnings

**"CAPI events not showing up"**
- Token missing `ads_management` permission
- Wrong pixel ID
- Run `capi-test.sh` with a test_event_code to debug in isolation

**"Purchase EMQ good, Lead EMQ bad"**
- Leads often have less user data (just email vs full checkout)
- Add phone field to lead forms
- Pass UTM parameters to capture fbc when fbclid present

---

## Invocation

When the user asks about:
- Meta Pixel setup, installation, base code
- Conversions API (CAPI), server-side tracking
- Event Match Quality (EMQ), matching parameters, signal quality
- iOS signal loss, cookie and ad-blocker tracking issues
- Facebook conversion tracking, event deduplication
- Pixel audit, what's missing from tracking

1. Read `$KIT/skills/pixel-capi/references/pixel-capi-reference.md` for the full knowledge base
2. If `workspace/brand/stack.md` exists in the user's project, read stored pixel/account ids from it; otherwise ask
3. Run the appropriate script for the task
4. Interpret EMQ scores against targets (9.3+ Purchase, 8.0+ Lead)
5. Provide prioritized fix list -- highest EMQ impact first
6. Say where each EMQ number came from: Meta's Dataset Quality API, or the labelled heuristic estimate
7. Never send a production event unless the user explicitly asked for one
8. If `workspace/brand/learnings.md` exists, log findings there

---
