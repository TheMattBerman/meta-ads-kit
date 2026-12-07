# Meta API notes

**Checked:** 2026-12-07. Re-check the changelog before relying on dates; `"$KIT/run.sh" doctor` prints the configured version and any known sunset.

## Graph / Marketing API versions

Source: Marketing API changelog (https://developers.facebook.com/docs/marketing-api/marketing-api-changelog) and Graph API versions (https://developers.facebook.com/docs/graph-api/changelog/versions).

| Version | Released | Marketing API availability |
|---|---|---|
| v27.0 | 2026-11-04 | current; **kit default** |
| v26.0 | 2026-07-29 | available, end date TBD |
| v25.0 | | available until 2027-02-23 |
| v24.0 | | ended 2026-11-10 |

History (why older literals were removed from the kit):

| Version | Where it was used | Status |
|---|---|---|
| v19.0 | pixel-capi scripts, generated snippets, reference doc | Graph API expired 2026-05-21 |
| v20.0 | (not used) | Graph API expired 2026-09-24 |
| v21.0 | PR #8 live adapter default | not an available Marketing API version; Graph API expires 2027-01-21 |
| v22.0 | ad-upload skill examples | not an available Marketing API version |

The kit reads `META_GRAPH_API_VERSION` (alias `GRAPH_API_VERSION`) and `META_GRAPH_API_BASE` once in `scripts/lib/config.sh`; the table above lives in `mk_known_version_sunsets`.

### v27.0 behaviour to surface

Ads created through the API get **product showcase** and **device expansion for Sales ad sets** turned on by default (v27 launch post: https://developers.facebook.com/blog/post/2026/11/04/introducing-graph-api-v27-and-marketing-api-v27/). Every `create-ad` proposal says so, so the user can review both in Ads Manager before activating.

### Advantage+ creative

`degrees_of_freedom_spec.creative_features_spec.standard_enhancements` has been unsupported since v22.0 (https://developers.facebook.com/blog/post/2025/01/17/marketing-api-v22-impacts-to-advantage-plus-creative-enhancements/). Opt in to individual features instead.

`asset_feed_spec` (https://developers.facebook.com/docs/marketing-api/ad-creative/asset-feed-spec/) needs `ad_formats` (e.g. `["SINGLE_IMAGE"]`) and `link_urls` (`[{"website_url": …}]`); CTAs go in `call_to_action_types`. `optimization_type` values documented: ASSET_CUSTOMIZATION, LANGUAGE, PLACEMENT, REGULAR, FORMAT_AUTOMATION.

### validate_only

`execution_options=["validate_only"]` on a POST validates without changing anything. The kit's `propose` sends it to Graph for pause, resume, budget and creative-swap proposals. (The CLI supports `--execution-options validate_only` only on `campaign update`, so the kit uses Graph for all object types.)

### Pixel / datasets

- AdsPixel has no CAPI-status field; requesting unknown fields fails the whole call (https://developers.facebook.com/docs/marketing-api/reference/ads-pixel/).
- Real Event Match Quality: `GET /{v}/dataset_quality?dataset_id=<pixel>&fields=web{event_name,event_match_quality}` (https://developers.facebook.com/docs/marketing-api/conversions-api/dataset-quality-api).

## Official Meta Ads CLI (`meta-ads` 1.3.1, 2026-10-30)

Source: https://developers.facebook.com/documentation/ads-commerce/ads-ai-connectors/ads-cli/command-reference, PyPI https://pypi.org/project/meta-ads/, and local `--help` (`uvx --python 3.12 --from meta-ads==1.3.1 meta ...`). Bundles `facebook_business` 26.0.4 (API v26.0).

- Auth: system user token in `ACCESS_TOKEN`; `AD_ACCOUNT_ID`; optional `BUSINESS_ID`. `meta auth status` checks it.
- Pattern: `meta [--output json|table|plain] [--no-input] [--force] ads <resource> <action> [options]`.
- Resources: `adaccount`, `page`, `campaign`, `adset`, `ad`, `creative`, `insights`, `dataset`, `catalog`, `product-feed`, `product-item`, `product-set`.
- `insights get`: `--date-preset`, `--time-increment`, `--fields`, `--breakdown`, `--sort`, `--limit`, `--campaign-id` / `--adset-id` / `--ad-id`. No `--level`, so it can't list per-ad rows for an account in one call; the kit reads insights from Graph.
- `campaign update` / `adset update`: `--status`, `--daily-budget` (minor units, e.g. cents), and on `campaign update` only, `--execution-options validate_only`.
- `ad update`: `--status`, `--creative-id`.
- `creative create`: `--name`, `--image`, `--page-id`, `--body`, `--title`, `--link-url`, `--call-to-action`, `--status`.
- `ad create`: `--adset-id`, `--name`, `--creative-id`, `--status` (default PAUSED).

The kit runs the CLI only from `apply`, as `meta` if installed, else `uvx --python 3.12 --from meta-ads==1.3.1 meta`.

## Official Meta Ads MCP server

`https://mcp.facebook.com/ads` (https://developers.facebook.com/documentation/ads-commerce/ads-ai-connectors/ads-mcp-server/ads-mcp-server-get-started). Uses a Meta login in the agent; no developer token. The kit doesn't call it from scripts. The root `SKILL.md` lets agents use its read-only tools and treats any create/update/upload/status/budget tool as a write that needs the user's explicit yes.

## social-cli

`@vishalgojha/social-cli` is deprecated on npm (`npm view @vishalgojha/social-cli deprecated`). The kit doesn't use it.
