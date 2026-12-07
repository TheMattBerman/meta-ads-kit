---
name: ad-upload
description: "Launch a new single-image Meta ad (always PAUSED) or swap the creative on an existing ad, from approved copy and an image. Use when the user wants to push new ads or refreshed creative to Meta. Nothing is created or changed without a proposal the user explicitly approves; the kit validates the payload, shows the proposal and v27 defaults, and only `apply` with the user's yes touches the account."
compatibility: "Part of meta-ads-kit. Proposals work in mock and read-only modes; apply needs META_KIT_MODE=live-approved, a token with ads_management, and the official Meta Ads CLI (`meta`, or uvx meta-ads==1.3.1)."
---

# Ad Upload

`KIT` is the meta-ads-kit root. This skill takes copy (from `ad-copy-generator`) and an image (the user's, or from `stealads-handoff`) and gets them into Meta safely:

```
validate payload → propose create-ad → user says yes → apply (creative + PAUSED ad) → review link
```

The kit never activates an ad. Turning one on is a separate `resume` proposal after the user has reviewed it in Ads Manager.

## Step 1: Build the payload

One JSON file per ad (see `$KIT/examples/create-ad.json`):

```json
{
  "name": "Summer Sale - Notes App - V1",
  "adset_id": "<ad set id>",
  "creative": {
    "name": "Summer Sale - Notes App",
    "page_id": "<Facebook Page id>",
    "image": "./images/notes-app.png",
    "headline": "Your notes, finally organized",
    "body": "3,000 teams switched this year. Here's why.",
    "link_url": "https://example.com/landing",
    "cta": "LEARN_MORE"
  },
  "status": "PAUSED"
}
```

- `image` is relative to the payload file. JPG or PNG only.
- `status` must be `PAUSED`; anything else is rejected.
- Ids are numeric strings. Ask the user for the ad set and Page if you don't have them (`workspace/brand/stack.md` may have them).

## Step 2: Check the copy and image

The kit checks required fields, PAUSED status, numeric ids, image presence and type, a valid CTA, and that a CTA has a `link_url`. Also check these before proposing, and tell the user about any misses:

| Element | Guideline |
|---|---|
| Headline | ≤ 40 characters (truncates on mobile beyond that) |
| Primary text | 50-500 characters; the first line carries the hook |
| Description | ≤ 30 characters |
| Image | ≥ 600×600 px; 1080×1080 (1:1) or 1080×1350 (4:5) recommended; under 30 MB |

Valid CTAs: `LEARN_MORE, SHOP_NOW, SIGN_UP, BOOK_TRAVEL, DOWNLOAD, GET_OFFER, GET_QUOTE, SUBSCRIBE, WATCH_MORE, APPLY_NOW, CONTACT_US, GET_DIRECTIONS, ORDER_NOW, REQUEST_TIME, SEE_MENU, SEND_MESSAGE, BUY_TICKETS, CALL_NOW`.

Meta no longer applies the old 20% image-text rule, but text-heavy images can still deliver worse; keep overlays short.

## Step 3: Propose

```bash
"$KIT/run.sh" propose create-ad --payload ./ads/notes-app-v1.json
```

This validates the payload, records the image's SHA-256, and writes a proposal with two steps: `meta ads creative create ...` then `meta ads ad create ... --status PAUSED`. It prints the proposal file and a `plan_hash`. Nothing is sent to Meta.

Show the user, in plain words:

- ad name, ad set, Page, headline, body, CTA, link, image file
- that it will be created **PAUSED** and costs nothing until activated
- **Marketing API v27 defaults:** "product showcase" and "device expansion" for Sales ad sets are on by default for ads created through the API. Tell the user to review both in Ads Manager before activating.
- the `plan_hash`

## Step 4: Explicit yes, then apply

Only after the user says yes to this proposal:

```bash
META_KIT_MODE=live-approved META_KIT_APPROVAL_ID="<who approved, short note>" \
  "$KIT/run.sh" apply --proposal <proposal file> --confirm <plan_hash>
```

`apply` refuses if the proposal expired (30 minutes), was edited, was already applied, belongs to another account, or the image file changed since the proposal. It runs Meta's `validate_only` check where the object exists, creates the creative, creates the PAUSED ad with the new creative id, writes one line to `audit.log`, and prints the Ads Manager link. Give the user that link.

For several ads, propose each one, show them together, and apply each only after the user approves the set (a "yes to all three" is fine if they saw all three).

## Refreshing copy on an existing ad (swap creative)

To keep an ad's history and learning, swap its creative rather than making a new ad. Create the new creative in Ads Manager (or as part of a `create-ad` you then pause), then:

```bash
"$KIT/run.sh" propose swap-creative --ad-id <ad_id> --creative-id <new_creative_id>
```

Tell the user the swap sends the ad back to review and may reset learning. Apply only after an explicit yes.

## Multi-variant creatives (asset_feed_spec)

The kit's `create-ad` makes a single-image creative. If the user wants Meta to mix several headlines and bodies (Advantage+ creative / dynamic creative), build it in Ads Manager, or use this current shape as the reference when they do it themselves:

```json
{
  "ad_formats": ["SINGLE_IMAGE"],
  "images": [{"hash": "<image hash>"}],
  "bodies": [{"text": "V1 body"}, {"text": "V2 body"}, {"text": "V3 body"}],
  "titles": [{"text": "Headline 1"}, {"text": "Headline 2"}],
  "descriptions": [{"text": "Description 1"}],
  "link_urls": [{"website_url": "https://example.com/landing"}],
  "call_to_action_types": ["LEARN_MORE"]
}
```

Notes:

- The old all-in-one Advantage+ "standard enhancements" switch is no longer supported (since v22). Opt in to individual creative features instead.
- Validate any hand-built payload with `execution_options=["validate_only"]` before creating anything; it returns errors without creating objects.
- Image hashes in a query string must be URL-encoded (`hashes=%5B%22<hash>%22%5D`); an unencoded `['…']` is treated as a glob by curl.
- Never put the access token in a URL; send `Authorization: Bearer`.

## Errors

| Graph code | Meaning | What to do |
|---|---|---|
| 190 | Token expired or invalid | New system user token in `ACCESS_TOKEN`; `"$KIT/run.sh" doctor --online` |
| 200 / 10 | Missing permission | Token needs `ads_management` (and Page access) to create ads |
| 100 | Invalid parameter | Read the message; usually a wrong id, field or CTA |
| 17 / 80004 / 613 | Rate limited | Wait a few minutes and retry the same `apply` (it re-checks state first) |
| 1487395 | Image hash invalid | Re-run the proposal so the image is uploaded again |
| 368 | Temporarily blocked | Review the account in Ads Manager |

If `apply` fails half-way (creative created, ad not), it says so in the output and `audit.log`. Don't re-apply blindly; check Ads Manager, then make a new proposal.

## Saving results

If `workspace/campaigns/<name>/` exists in the user's project, save `<creative>.upload.json` with the ad name, ad id, creative id, ad set id, status `PAUSED` and the review link, and add a row to `workspace/brand/assets.md` if that file exists.

## Don'ts

- Don't activate ads as part of upload. Activation is a separate `resume` proposal.
- Don't call Graph or Meta Ads MCP write tools directly to create or change ads; use propose/apply.
- Don't put tokens in commands, URLs or files.
- Don't use WebP; stick to JPG/PNG.
