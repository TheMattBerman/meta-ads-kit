#!/usr/bin/env python3
"""Offline eval harness for meta-ads-kit (deterministic, no network, no spend).

Every live code path runs against PATH shims (evals/shims/curl, evals/shims/meta)
that serve recorded fixtures and fail on any unmocked request. Prints PASS/FAIL
per check and `RESULT: N passed, M failed`; exits 1 on any failure.
Python 3 stdlib only.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SHIMS = ROOT / "evals" / "shims"
GRAPH = ROOT / "evals" / "fixtures" / "graph"
GOLDEN = ROOT / "examples" / "golden"
TOKEN = "eval-token-not-real"
# Built from parts so this file doesn't match the hygiene greps it implements.
OLD_VERSIONS = "|".join(rf"v{n}\.0" for n in ("19", "21", "22"))
OLD_PLATFORM = "open" + "claw|clawd" + "bot"
NOW = "2026-12-07T12:00:00Z"

RESULTS = {"pass": 0, "fail": 0}
FAILURES: list[str] = []


def check(cond: bool, name: str, detail: str = "") -> bool:
    if cond:
        RESULTS["pass"] += 1
        print(f"PASS {name}")
    else:
        RESULTS["fail"] += 1
        FAILURES.append(name)
        print(f"FAIL {name}")
        if detail:
            for line in detail.strip().splitlines()[:25]:
                print(f"     {line}")
    return cond


class Sandbox:
    """Isolated HOME / META_KIT_HOME / shim log for one scenario."""

    def __init__(self) -> None:
        self.dir = Path(tempfile.mkdtemp(prefix="meta-kit-eval-"))
        self.home = self.dir / "home"
        self.kit_home = self.home / "kit"
        self.log = self.dir / "shim.log"
        self.home.mkdir(parents=True)

    def env(self, **extra: str) -> dict[str, str]:
        env = {
            "PATH": f"{SHIMS}{os.pathsep}{os.environ.get('PATH', '')}",
            "HOME": str(self.home),
            "TMPDIR": os.environ.get("TMPDIR", "/tmp"),
            "META_KIT_HOME": str(self.kit_home),
            "META_KIT_ENV_FILE": "/dev/null",
            "META_KIT_CONFIG": str(ROOT / "ad-config.example.json"),
            "META_KIT_NOW": NOW,
            "META_KIT_SHIM_LOG": str(self.log),
            "ACCESS_TOKEN": TOKEN,
            "AD_ACCOUNT_ID": "act_123",
            "META_GRAPH_API_BASE": "https://graph.invalid",
        }
        env.update(extra)
        return {k: v for k, v in env.items() if v is not None}

    def run(self, args: list[str], cwd: Path = ROOT, **extra: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(args, cwd=cwd, env=self.env(**extra), text=True, capture_output=True)

    def kit(self, *args: str, **extra: str) -> subprocess.CompletedProcess[str]:
        return self.run([str(ROOT / "run.sh"), *args], **extra)

    def records(self) -> list[dict]:
        if not self.log.exists():
            return []
        return [json.loads(line) for line in self.log.read_text().splitlines() if line.strip()]

    def reset_log(self) -> None:
        if self.log.exists():
            self.log.unlink()

    def cleanup(self) -> None:
        shutil.rmtree(self.dir, ignore_errors=True)


def out(p: subprocess.CompletedProcess[str]) -> str:
    return f"exit={p.returncode}\n--stdout--\n{p.stdout}\n--stderr--\n{p.stderr}"


def sh_files() -> list[Path]:
    files = [ROOT / "run.sh", ROOT / "install.sh", ROOT / "uninstall.sh"]
    files += sorted((ROOT / "scripts").glob("*.sh"))
    files += sorted((ROOT / "scripts" / "lib").glob("*.sh"))
    files += sorted((ROOT / "scripts" / "test").glob("*.sh"))
    files += sorted((ROOT / "skills").glob("*/scripts/*.sh"))
    return files


# ---------------------------------------------------------------- 1. static
def eval_static() -> None:
    for f in sh_files():
        p = subprocess.run(["bash", "-n", str(f)], text=True, capture_output=True)
        check(p.returncode == 0, f"bash -n {f.relative_to(ROOT)}", p.stderr)
    if shutil.which("shellcheck"):
        p = subprocess.run(["shellcheck", "-S", "warning", *map(str, sh_files())], text=True, capture_output=True)
        check(p.returncode == 0, "shellcheck -S warning", p.stdout + p.stderr)
    else:
        print("SKIP shellcheck (not installed)")
    # Nothing may bypass the curl shim.
    hits = []
    for base in ("scripts", "skills"):
        for f in (ROOT / base).rglob("*"):
            if f.is_file() and f.suffix in (".sh", ".md", ".jq"):
                text = f.read_text(errors="ignore")
                if "/usr/bin/curl" in text or "command curl" in text:
                    hits.append(str(f.relative_to(ROOT)))
    check(not hits, "no /usr/bin/curl or `command curl` in scripts/ skills/", "\n".join(hits))
    # Bash 3.2 (macOS) portability.
    bad = []
    for f in sh_files():
        text = "\n".join(ln for ln in f.read_text().splitlines() if not ln.lstrip().startswith("#"))
        for pat in (r"\$\{[A-Za-z_][A-Za-z0-9_]*,,\}", r"\$\{[A-Za-z_][A-Za-z0-9_]*\^\^\}", r"declare -A", r"\bmapfile\b", r"\breadarray\b", r"\bbc\b -l", r"\| *bc\b"):
            if re.search(pat, text):
                bad.append(f"{f.relative_to(ROOT)}: {pat}")
    check(not bad, "bash 3.2 portable (no ${x,,}, declare -A, mapfile, bc)", "\n".join(bad))
    p = subprocess.run([str(ROOT / "scripts" / "test" / "test_live_adapter.sh")], text=True, capture_output=True,
                       env={**os.environ, "META_KIT_CONFIG": str(ROOT / "ad-config.example.json")})
    check(p.returncode == 0 and "0 failed" in p.stdout, "scripts/test/test_live_adapter.sh (PR #8 transform tests)", out(p))


# ---------------------------------------------------------------- 2. mock goldens
REPORTS = ["daily-check", "overview", "campaigns", "bleeders", "winners", "fatigue", "efficiency", "recommend", "pacing"]


def eval_mock_goldens() -> None:
    sb = Sandbox()
    try:
        for cmd in REPORTS:
            p = sb.kit(cmd, META_KIT_MODE="mock")
            golden = (GOLDEN / f"mock-{cmd}.txt").read_text()
            check(p.returncode == 0 and p.stdout == golden, f"mock {cmd} matches examples/golden/mock-{cmd}.txt", out(p))
        p = sb.kit("overview", "--preset", "last_30d", META_KIT_MODE="mock")
        check(p.returncode == 0 and "Spend (last_30d)" in p.stdout and "(mock: last_7d data)" in p.stdout
              and p.stdout == (GOLDEN / "mock-overview-last_30d.txt").read_text(),
              "mock overview --preset last_30d labels last_30d + (mock: last_7d data)", out(p))
        p = sb.kit("daily-check", "--output", "json", META_KIT_MODE="mock")
        try:
            got = json.loads(p.stdout)
            want = json.loads((GOLDEN / "mock-daily-check.json").read_text())
            ok = got == want
        except ValueError:
            ok = False
        check(p.returncode == 0 and ok, "mock daily-check --output json matches golden", out(p))
        check(sb.records() == [], "mock mode makes zero shim calls", json.dumps(sb.records())[:500])
        snaps = list((sb.kit_home / "local" / "outputs" / "mock").glob("20261207T120000Z-*-insights-*.json"))
        check(len(snaps) > 0 and not (sb.kit_home / "local" / "outputs" / "live").exists(),
              "mock snapshots go to outputs/mock/<ts>-<pid>-<label>.json", "\n".join(map(str, snaps)))
    finally:
        sb.cleanup()


# ---------------------------------------------------------------- 3. env precedence
def eval_env_precedence() -> None:
    sb = Sandbox()
    try:
        envf = sb.dir / ".env"
        envf.write_text("META_KIT_MODE=read-only  # inline comment\nMETA_KIT_DEFAULT_PRESET=last_14d # c\nbad-key=1\n")
        p = sb.kit("doctor", META_KIT_MODE="mock", META_KIT_ENV_FILE=str(envf))
        check(p.returncode == 0 and "mode=mock" in p.stdout, ".env does not override command-line META_KIT_MODE", out(p))
        check(sb.records() == [], "forced mock doctor makes no shim calls", json.dumps(sb.records())[:300])
        check("invalid .env key" in p.stderr, ".env parser rejects invalid keys", out(p))
        p = sb.kit("overview", META_KIT_MODE="mock", META_KIT_ENV_FILE=str(envf))
        check(p.returncode == 0 and "Spend (last_14d)" in p.stdout, ".env parser strips unquoted trailing # comments", out(p))
        check(f"len {len(TOKEN)}" in sb.kit("doctor", META_KIT_MODE="mock").stdout and TOKEN not in sb.kit("doctor", META_KIT_MODE="mock").stdout,
              "doctor prints access_token=present (len N), never the token")
        p = sb.kit("doctor", META_KIT_MODE="read-only", ACCESS_TOKEN="")
        check(p.returncode != 0, "doctor exits non-zero in read-only without a token", out(p))
    finally:
        sb.cleanup()


# ---------------------------------------------------------------- 4/5. live read path + preset
def insights_calls(records: list[dict]) -> list[dict]:
    return [r for r in records if r.get("tool") == "curl" and r.get("path", "").endswith("/insights")]


def eval_live_read() -> None:
    sb = Sandbox()
    try:
        p = sb.kit("daily-check", META_KIT_MODE="read-only")
        golden = (GOLDEN / "live-daily-check.txt").read_text()
        check(p.returncode == 0 and p.stdout == golden, "read-only daily-check via shim matches golden", out(p))
        recs = sb.records()
        check(len(recs) == 10, "daily-check fetches one bundle (10 Graph calls, memoized)", f"{len(recs)} calls")
        check(all(not r["token_in_argv"] for r in recs), "token never in curl argv/URL")
        check(all(r["auth_header"] for r in recs), "every Graph call sends Authorization: Bearer")
        check(all(r["path"].startswith("/v27.0/") for r in recs), "Graph calls use v27.0 by default")
        check(all(r.get("exit") == 0 for r in recs), "no unmocked requests")
        snaps = list((sb.kit_home / "local" / "outputs" / "live").glob("*.json"))
        check(len(snaps) == 1 and TOKEN not in snaps[0].read_text(), "live snapshot written to outputs/live/ without token")

        sb.reset_log()
        p = sb.kit("daily-check", "--preset", "last_30d", META_KIT_MODE="read-only")
        calls = insights_calls(sb.records())
        level = [c for c in calls if c["params"].get("level") in ("campaign", "ad")]
        period = [c for c in level if c["params"].get("date_preset") != "today"]
        today = [c for c in calls if c["params"].get("date_preset") == "today"]
        check(p.returncode == 0 and len(period) == 3 and all(c["params"]["date_preset"] == "last_30d" for c in period),
              "--preset last_30d reaches campaign/ad insights calls", json.dumps([c["params"] for c in calls], indent=1)[:1500])
        check(len(today) == 2, "pacing calls use date_preset=today")
        daily = [c for c in calls if c["params"].get("time_increment") == "1"]
        check(len(daily) == 1 and daily[0]["params"]["date_preset"] == "last_30d", "fatigue series uses the preset with time_increment=1")
        check("Spend (last_30d)" in p.stdout and "Winners: last_30d" in p.stdout, "labels show last_30d", out(p))
        p = sb.kit("overview", "--preset", "last_2y", META_KIT_MODE="mock")
        check(p.returncode != 0 and "invalid --preset" in p.stderr, "invalid preset rejected", out(p))
    finally:
        sb.cleanup()


# ---------------------------------------------------------------- 6. pagination
def eval_pagination() -> None:
    sb = Sandbox()
    try:
        routes = str(GRAPH / "routes-pagination.json")
        p = sb.kit("winners", "--output", "json", META_KIT_MODE="read-only", META_KIT_SHIM_EXTRA_ROUTES=routes)
        try:
            rows = json.loads(p.stdout)["rows"]
            truncated = json.loads(p.stdout)["truncated"]
        except (ValueError, KeyError):
            rows, truncated = [], None
        names = [r["ad_name"] for r in rows]
        check(p.returncode == 0 and "UGC Retargeting - Testimonial" in names and truncated is False,
              "two-page ad insights are merged", out(p))
        page2 = [r for r in sb.records() if r.get("params", {}).get("after") == "PAGE2"]
        check(len(page2) == 1 and not page2[0]["token_in_argv"] and page2[0]["auth_header"],
              "paging.next followed with header auth after stripping access_token")
        sb.reset_log()
        p = sb.kit("winners", META_KIT_MODE="read-only", META_KIT_SHIM_EXTRA_ROUTES=routes, META_KIT_MAX_PAGES="1")
        check(p.returncode == 0 and "WARN: truncated at 1 pages" in p.stderr and "(truncated" in p.stdout,
              "page cap prints WARN and a (truncated) banner", out(p))
    finally:
        sb.cleanup()


# ---------------------------------------------------------------- 7. graph error
def eval_graph_error() -> None:
    sb = Sandbox()
    try:
        p = sb.kit("daily-check", META_KIT_MODE="read-only", META_KIT_SHIM_EXTRA_ROUTES=str(GRAPH / "routes-error-190.json"))
        check(p.returncode != 0, "Graph 190 exits non-zero", out(p))
        check("Graph 190" in p.stderr and "token" in p.stderr.lower() and "HINT" in p.stderr, "stderr has Graph 190 + token hint", out(p))
        check("No bleeders" not in p.stdout and "Bleeders" not in p.stdout, "no partial report rendered on Graph error", out(p))
        check(TOKEN not in p.stderr + p.stdout, "error output does not leak the token")
    finally:
        sb.cleanup()


# ---------------------------------------------------------------- 8/9/10. winners, thresholds, currency
def eval_winners_thresholds_currency() -> None:
    sb = Sandbox()
    try:
        p = sb.kit("winners", META_KIT_MODE="mock")
        check(p.returncode == 0 and "Carousel - Pain Points" not in p.stdout and "Discount Reminder" not in p.stdout,
              "winners exclude bleeders (Carousel - Pain Points, Discount Reminder)", out(p))
        cfg = json.loads((ROOT / "ad-config.example.json").read_text())
        cfg["alerts"]["spend_pace_alert_pct"] = 5
        cfgf = sb.dir / "ad-config.json"
        cfgf.write_text(json.dumps(cfg))
        p = sb.kit("pacing", "--config", str(cfgf), META_KIT_MODE="mock")
        check(p.returncode == 0 and "Status: OVERSPENDING" in p.stdout, "alerts.spend_pace_alert_pct=5 turns pacing OVERSPENDING", out(p))
        p = sb.kit("pacing", META_KIT_MODE="mock")
        check("Status: ON PACE" in p.stdout, "default spend_pace_alert_pct=15 is ON PACE", out(p))
        cfg2 = json.loads((ROOT / "ad-config.example.json").read_text())
        cfg2["alerts"]["bleeder_frequency_threshold"] = 5
        cfg2["benchmarks"]["target_cpa"] = 100
        f2 = sb.dir / "ad-config-2.json"
        f2.write_text(json.dumps(cfg2))
        p = sb.kit("bleeders", "--config", str(f2), META_KIT_MODE="mock")
        check("Discount Reminder" not in p.stdout and "Carousel - Pain Points" in p.stdout and "HIGH_CPA" not in p.stdout,
              "bleeders read alerts.bleeder_frequency_threshold and benchmarks.target_cpa", out(p))
        p = sb.kit("pacing", META_KIT_MODE="read-only", META_KIT_SHIM_EXTRA_ROUTES=str(GRAPH / "routes-jpy.json"))
        check(p.returncode == 0 and "daily target 23000 JPY" in p.stdout, "JPY budgets are not divided by 100", out(p))
        p = sb.kit("pacing", META_KIT_MODE="read-only")
        check("daily target $230.00" in p.stdout and "Lifetime-budget campaigns/ad sets: 1" in p.stdout,
              "USD budgets in major units; lifetime-only campaigns shown as n/a (lifetime)", out(p))
    finally:
        sb.cleanup()


# ---------------------------------------------------------------- 11. mutation gating
def propose(sb: Sandbox, *args: str, mode: str = "read-only", **extra: str) -> tuple[subprocess.CompletedProcess[str], dict]:
    p = sb.kit("propose", *args, "--output", "json", META_KIT_MODE=mode, **extra)
    try:
        return p, json.loads(p.stdout.strip().splitlines()[-1])
    except (ValueError, IndexError):
        return p, {}


def eval_mutation_gating() -> None:
    sb = Sandbox()
    try:
        p, prop = propose(sb, "pause", "--ad-id", "3303003")
        check(p.returncode == 0 and len(prop.get("plan_hash", "")) == 12, "propose pause (read-only) writes a proposal + plan_hash", out(p))
        recs = sb.records()
        validate = [r for r in recs if r.get("method") == "POST" and r["params"].get("execution_options") == '["validate_only"]']
        check(len(validate) == 1, "propose in read-only records one validate_only Graph call")
        check(not [r for r in recs if r.get("tool") == "meta"], "propose never runs the meta CLI")
        f, h = prop.get("proposal", ""), prop.get("plan_hash", "")
        body = json.loads(Path(f).read_text()) if f else {}
        check(body.get("schema") == "meta-ads-kit/proposal@1" and body.get("spend_impact") == "stops delivery"
              and body.get("target", {}).get("current") == {"status": "ACTIVE"} and body.get("expires_at") == "2026-12-07T12:30:00Z",
              "proposal has schema, spend_impact, current state, 30-minute expiry")

        p = sb.kit("apply", "--proposal", f, "--confirm", h, META_KIT_MODE="read-only")
        check(p.returncode != 0 and "blocked in mode 'read-only'" in p.stderr, "apply in read-only fails", out(p))
        p = sb.kit("apply", "--proposal", f, "--confirm", h, META_KIT_MODE="live-approved")
        check(p.returncode != 0 and "META_KIT_APPROVAL_ID" in p.stderr, "apply without META_KIT_APPROVAL_ID fails", out(p))
        p = sb.kit("apply", "--proposal", f, "--confirm", "000000000000", META_KIT_MODE="live-approved", META_KIT_APPROVAL_ID="eval")
        check(p.returncode != 0 and "does not match" in p.stderr, "apply with the wrong --confirm fails", out(p))
        p = sb.kit("apply", "--proposal", f, "--confirm", h, META_KIT_MODE="live-approved", META_KIT_APPROVAL_ID="eval",
                   META_KIT_NOW="2026-12-07T12:31:00Z")
        check(p.returncode != 0 and "expired" in p.stderr, "apply on an expired proposal fails", out(p))
        p = sb.kit("apply", "--proposal", f, "--confirm", h, META_KIT_MODE="live-approved", META_KIT_APPROVAL_ID="eval",
                   META_KIT_SHIM_EXTRA_ROUTES=str(GRAPH / "routes-drift.json"))
        check(p.returncode != 0 and "changed since the proposal" in p.stderr, "apply after drift fails", out(p))
        p = sb.kit("apply", "--proposal", f, "--confirm", h, META_KIT_MODE="live-approved", META_KIT_APPROVAL_ID="eval",
                   AD_ACCOUNT_ID="act_999")
        check(p.returncode != 0 and "AD_ACCOUNT_ID" in p.stderr, "apply on another account fails", out(p))
        tampered = sb.dir / "tampered.json"
        t = json.loads(Path(f).read_text())
        t["change"] = {"status": "ACTIVE"}
        tampered.write_text(json.dumps(t))
        p = sb.kit("apply", "--proposal", str(tampered), "--confirm", h, META_KIT_MODE="live-approved", META_KIT_APPROVAL_ID="eval")
        check(p.returncode != 0 and "modified" in p.stderr, "apply on an edited proposal fails", out(p))
        check(not [r for r in sb.records() if r.get("tool") == "meta"], "no meta CLI call from any refused apply")
        audit = sb.kit_home / "local" / "audit.log"
        check(not audit.exists(), "refused applies write no audit line")

        sb.reset_log()
        p = sb.kit("apply", "--proposal", f, "--confirm", h, META_KIT_MODE="live-approved", META_KIT_APPROVAL_ID="eval",
                   META_KIT_EVAL_ALLOW_APPLY="1")
        metas = [r for r in sb.records() if r.get("tool") == "meta"]
        check(p.returncode == 0 and len(metas) == 1 and metas[0]["command"] == ["ads", "ad", "update", "3303003", "--status", "PAUSED"],
              "valid apply runs exactly one `meta ads ad update 3303003 --status PAUSED`", out(p) + json.dumps(metas))
        check(metas and not metas[0]["token_in_argv"] and metas[0]["env_token_present"], "meta CLI gets the token via env, not argv")
        lines = audit.read_text().splitlines() if audit.exists() else []
        check(len(lines) == 1 and TOKEN not in lines[0] and json.loads(lines[0])["result"] == "ok"
              and json.loads(lines[0])["approval_id"] == "eval", "audit.log has one line, no token", "\n".join(lines))
        check("adsmanager.facebook.com" in p.stdout, "apply prints the Ads Manager link", out(p))
        p = sb.kit("apply", "--proposal", f, "--confirm", h, META_KIT_MODE="live-approved", META_KIT_APPROVAL_ID="eval",
                   META_KIT_EVAL_ALLOW_APPLY="1")
        check(p.returncode != 0 and "already applied" in p.stderr, "a proposal cannot be applied twice", out(p))

        # budget guard
        p, _ = propose(sb, "set-daily-budget", "--campaign-id", "1201001", "--daily-budget", "300")
        check(p.returncode != 0 and "--allow-large-change" in p.stderr, "budget change over ±50% needs --allow-large-change", out(p))
        p, prop = propose(sb, "set-daily-budget", "--campaign-id", "1201001", "--daily-budget", "300", "--allow-large-change")
        body = json.loads(Path(prop["proposal"]).read_text()) if prop.get("proposal") else {}
        check(p.returncode == 0 and "LARGE CHANGE" in body.get("spend_impact", "")
              and body.get("commands", [[]])[0][-2:] == ["--daily-budget", "30000"],
              "large change is recorded as needing explicit confirmation; CLI budget in minor units", out(p))
        p, prop = propose(sb, "set-daily-budget", "--campaign-id", "1201001", "--daily-budget", "120")
        body = json.loads(Path(prop["proposal"]).read_text()) if prop.get("proposal") else {}
        check(p.returncode == 0 and body.get("spend_impact") == "budget 150.00 -> 120.00 USD/day (-20%)", "budget spend_impact wording", out(p))

        # create-ad
        payload = json.loads((ROOT / "examples" / "create-ad.json").read_text())
        (sb.dir / "example-image.png").write_bytes((ROOT / "examples" / "example-image.png").read_bytes())
        active = dict(payload, status="ACTIVE")
        (sb.dir / "active.json").write_text(json.dumps(active))
        p, _ = propose(sb, "create-ad", "--payload", str(sb.dir / "active.json"), mode="mock")
        check(p.returncode != 0 and "PAUSED" in p.stderr, "propose create-ad rejects non-PAUSED status", out(p))
        missing = json.loads(json.dumps(payload))
        missing["creative"]["image"] = "./nope.png"
        (sb.dir / "missing.json").write_text(json.dumps(missing))
        p, _ = propose(sb, "create-ad", "--payload", str(sb.dir / "missing.json"), mode="mock")
        check(p.returncode != 0 and "image not found" in p.stderr, "propose create-ad fails on a missing image", out(p))
        p, prop = propose(sb, "create-ad", "--payload", str(ROOT / "examples" / "create-ad.json"), mode="mock")
        body = json.loads(Path(prop["proposal"]).read_text()) if prop.get("proposal") else {}
        cmds = body.get("commands", [])
        check(p.returncode == 0 and len(cmds) == 2 and cmds[1][-2:] == ["--status", "PAUSED"] and "product showcase" in body.get("spend_impact", ""),
              "propose create-ad: creative create + PAUSED ad create, v27 defaults surfaced", out(p))
        p, _ = propose(sb, "delete", "--ad-id", "3303003", mode="mock")
        check(p.returncode != 0 and "not supported" in p.stderr, "delete stays unsupported", out(p))
        check(not [r for r in sb.records() if r.get("tool") == "meta" and r.get("exit") == 0 and r["command"][1] != "ad"],
              "no other mutations executed")
    finally:
        sb.cleanup()


# ---------------------------------------------------------------- 12/13. skill + version greps
def eval_skill_greps() -> None:
    skill_files = [ROOT / "SKILL.md", *sorted((ROOT / "skills").rglob("SKILL.md"))]
    bad = []
    for f in skill_files:
        text = f.read_text()
        if "status=ACTIVE" in text:
            bad.append(f"{f.relative_to(ROOT)}: status=ACTIVE")
        if "access_token=" in text:
            bad.append(f"{f.relative_to(ROOT)}: access_token=")
        for m in re.finditer(r"-X POST[^\n]*\n?[^\n]*graph\.facebook\.com/[^\s\"']*/(ads|adcreatives|adimages)", text):
            bad.append(f"{f.relative_to(ROOT)}: raw POST {m.group(0)[:60]}")
    check(not bad, "no raw mutation recipes or token-in-URL in SKILL.md files", "\n".join(bad))
    for f in skill_files:
        text = f.read_text()
        fm = text.split("---", 2)[1] if text.startswith("---") else ""
        keys = re.findall(r"^([A-Za-z_][\w-]*):", fm, flags=re.M)
        check(keys and set(keys) <= {"name", "description", "compatibility"} and "name" in keys and "description" in keys,
              f"frontmatter is name/description/compatibility only: {f.relative_to(ROOT)}", str(keys))
    root = (ROOT / "SKILL.md").read_text()
    check('"$KIT/run.sh"' in root and "./run.sh" not in root, "root SKILL.md runs commands as \"$KIT/run.sh\"")
    hits = []
    for f in ROOT.rglob("*"):
        if ".git" in f.parts or not f.is_file() or f.suffix in (".png",):
            continue
        rel = f.relative_to(ROOT)
        if str(rel) == "docs/meta-api-notes.md":
            continue
        text = f.read_text(errors="ignore")
        if re.search(OLD_VERSIONS, text):
            hits.append(str(rel))
        if re.search(OLD_PLATFORM, text, flags=re.I) and "CHANGELOG" not in str(rel):
            hits.append(f"{rel} (old platform)")
    check(not hits, "no expired Graph versions or old agent-platform references outside docs/meta-api-notes.md", "\n".join(hits))


# ---------------------------------------------------------------- 14/15. pixel scripts
def eval_pixel_scripts() -> None:
    sb = Sandbox()
    s = ROOT / "skills" / "pixel-capi" / "scripts"
    try:
        p = sb.run([str(s / "pixel-audit.sh"), "act_123"])
        recs = sb.records()
        check(not any("is_capi_setup" in json.dumps(r) for r in recs), "pixel-audit requests no is_capi_setup")
        check("Eval Pixel" in p.stdout and "Purchase EMQ: 8.7" in p.stdout and "Broken Pixel" in p.stdout and "Audit complete" in p.stdout,
              "pixel-audit continues past a failing pixel and reports real EMQ", out(p))
        check("Graph 100" in p.stderr and "fetch_failed" not in p.stdout + p.stderr, "Graph 400 bodies are printed (not fetch_failed)", out(p))
        check(all(not r["token_in_argv"] and r["auth_header"] for r in recs if r.get("tool") == "curl"), "pixel-audit uses header auth only")

        sb.reset_log()
        p = sb.run([str(s / "emq-check.sh"), "555000111"])
        dq = [r for r in sb.records() if r.get("path", "").endswith("/dataset_quality")]
        check(p.returncode == 0 and len(dq) == 1 and "Purchase             EMQ 8.7 / 10" in p.stdout, "emq-check prints real EMQ from dataset_quality", out(p))
        p = sb.run([str(s / "emq-check.sh"), "555000999"])
        check(p.returncode != 0 and "Graph 100" in p.stderr, "emq-check surfaces Graph errors", out(p))

        sb.reset_log()
        p = sb.run([str(s / "capi-test.sh"), "555000111", "TESTEVAL"])
        posts = [r for r in sb.records() if r.get("method") == "POST"]
        ok = p.returncode == 0 and len(posts) == 2
        sha = lambda v: hashlib.sha256(v.encode()).hexdigest()  # noqa: E731
        want = {"em": sha("test@example.com"), "ph": sha("15555550100"), "fn": sha("john"), "ln": sha("doe"),
                "ct": sha("newyork"), "st": sha("ny"), "zp": sha("10001"), "country": sha("us")}
        ud = {}
        if ok:
            purchase = json.loads(posts[1]["params"]["data"])[0]
            ud = purchase["user_data"]
            ok = all(posts_r["params"].get("test_event_code") == "TESTEVAL" for posts_r in posts)
        check(ok and all(re.fullmatch(r"[0-9a-f]{64}", ud.get(k, "")) and ud.get(k) == v for k, v in want.items()),
              "capi-test hashes are 64-hex sha256 of the documented test values; test code always set", out(p) + json.dumps(ud))

        sb.reset_log()
        p = sb.run([str(s / "capi-send.sh"), "123", "Purchase", "--email", "a@b.co"])
        check(p.returncode != 0 and sb.records() == [], "capi-send without --test-code or --production --yes refuses before any call", out(p))
        p = sb.run([str(s / "capi-send.sh"), "123", "Purchase", "--email", "a@b.co", "--production"])
        check(p.returncode != 0 and sb.records() == [], "capi-send --production without --yes refuses", out(p))
        p = sb.run([str(s / "capi-send.sh"), "123", "Purchase", "--email", "a@b.co", "--dry-run"], ACCESS_TOKEN="")
        check(p.returncode == 0 and "DRY RUN" in p.stdout and sb.records() == [], "capi-send --dry-run needs no token and no network", out(p))
        p = sb.run([str(s / "capi-send.sh"), "555000111", "Purchase", "--email", "a@b.co", "--value", "10", "--production", "--yes"])
        check(p.returncode == 0 and "PRODUCTION event to pixel 'Eval Pixel'" in p.stdout and "SUCCESS" in p.stdout,
              "capi-send --production --yes warns with pixel name, then sends", out(p))
        id_line = [ln for ln in p.stdout.splitlines() if ln.startswith("Event ID:")]
        check(bool(id_line) and re.fullmatch(r"Event ID: evt_\d+_[0-9a-f]{16}", id_line[0]) is not None, "event ids are clean (no pipefail junk)", "\n".join(id_line))

        sb.reset_log()
        p = sb.run([str(s / "pixel-setup.sh"), "NextJS", "123"])
        check(p.returncode == 0 and "graph.facebook.com/v27.0" in p.stdout.replace("${GRAPH_VERSION}", "v27.0").replace("GRAPH_VERSION = 'v27.0'", "graph.facebook.com/v27.0")
              and "access_token=" not in p.stdout and "sec-fetch-site" in p.stdout and "split(',')[0]" in p.stdout
              and "req.ip ??" not in p.stdout and "function getCookie" in p.stdout,
              "pixel-setup nextjs: header auth, same-origin check, first XFF hop, getCookie defined", out(p)[:2000])
        for plat in ("shopify", "wordpress", "webflow", "ghl", "clickfunnels", "custom"):
            p = sb.run([str(s / "pixel-setup.sh"), plat, "123"], ACCESS_TOKEN="")
            check(p.returncode == 0 and "access_token" not in p.stdout and "v1" + "9" not in p.stdout, f"pixel-setup {plat}: no token in URLs", out(p)[:800])
    finally:
        sb.cleanup()


# ---------------------------------------------------------------- 16. stealads handoff
def eval_stealads() -> None:
    sb = Sandbox()
    try:
        p = sb.kit("stealads-handoff", META_KIT_MODE="mock")
        files = list((sb.kit_home / "local" / "stealads").glob("*/stealads-handoff.json"))
        check(p.returncode == 0 and len(files) == 1 and files[0].parent.name == "2026-12-07", "handoff written to local/stealads/<date>/", out(p))
        h = json.loads(files[0].read_text()) if files else {}
        names = {r["ad_name"]: r["reasons"] for r in h.get("refresh_needed", [])}
        check(h.get("status") == "ready" and h.get("campaign_handoff", {}).get("offer", "x") is None, "status ready, offer null")
        check("FATIGUED" in names.get("Carousel - Pain Points", []) and "BLEEDER" in names.get("Carousel - Pain Points", [])
              and "HIGH_FREQUENCY" in names.get("Discount Reminder", []), "refresh list has Carousel (FATIGUED/BLEEDER) and Discount Reminder (HIGH_FREQUENCY)", json.dumps(names))
        raw = files[0].read_text() if files else ""
        check(TOKEN not in raw and "access_token" not in raw, "handoff contains no token")
        check(sb.records() == [], "handoff in mock makes zero network calls")
        golden = json.loads((GOLDEN / "stealads-handoff.mock.json").read_text())
        h2 = dict(h, generated_at="<generated_at>")
        check(h2 == golden, "handoff matches examples/golden/stealads-handoff.mock.json")
        healthy = sb.dir / "healthy.json"
        data = json.loads((ROOT / "scripts" / "fixtures" / "insights.last_7d.json").read_text())
        data["ad_insights"] = [a for a in data["ad_insights"] if a["ad_id"] in ("3303001", "3303004")]
        data["ad_daily"] = [a for a in data["ad_daily"] if a["ad_id"] in ("3303001", "3303004")]
        healthy.write_text(json.dumps(data))
        p = sb.kit("stealads-handoff", "--from-snapshot", str(healthy), "--output", "json", META_KIT_MODE="mock")
        try:
            hh = json.loads(p.stdout)
        except ValueError:
            hh = {}
        check(p.returncode == 0 and hh.get("status") == "nothing_to_refresh" and hh.get("refresh_needed") == [],
              "healthy snapshot gives status nothing_to_refresh", out(p))
        p = sb.kit("daily-check", META_KIT_MODE="mock")
        check("Creative refresh suggested: 2 ads → ./run.sh stealads-handoff" in p.stdout, "daily-check ends with the refresh suggestion", out(p))
        skill = (ROOT / "skills" / "stealads-handoff" / "SKILL.md").read_text()
        check(all(t in skill for t in ("whoami", "get_capabilities", "list_brands", "search_advertisers", "create_campaign",
                                       "confirm: true", "idempotency_key", "OFFER_CONFLICT", "get_ad_status", "show_ad_gallery")),
              "stealads-handoff skill covers access, research, preview/confirm, polling")
    finally:
        sb.cleanup()


# ---------------------------------------------------------------- 17. install
def eval_install() -> None:
    sb = Sandbox()
    try:
        clone = sb.dir / "clone"
        files = subprocess.run(["git", "ls-files", "-co", "--exclude-standard"], cwd=ROOT, text=True, capture_output=True).stdout.split()
        for rel in files:
            src = ROOT / rel
            if src.is_file():
                dst = clone / rel
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(src, dst)
        for dummy in (".env", ".env.client.local", "ad-config.json"):
            (clone / dummy).write_text("ACCESS_TOKEN=should-not-install\n")
        for d in ("local", "workspace", "memory"):
            (clone / d).mkdir(exist_ok=True)
            (clone / d / "x.txt").write_text("state\n")
        target = sb.dir / "skills"
        p = sb.run([str(clone / "install.sh"), "--target", str(target), "--dry-run"], cwd=clone)
        check(p.returncode == 0 and "excludes:" in p.stdout and ".env" in p.stdout and not target.exists(), "install --dry-run lists excludes, copies nothing", out(p))
        p = sb.run([str(clone / "install.sh"), "--target", str(target)], cwd=clone)
        inst = target / "meta-ads-kit"
        present = [x for x in (".env", ".env.client.local", "ad-config.json", "local", "workspace", "memory", "evals", ".git") if (inst / x).exists()]
        check(p.returncode == 0 and (inst / "SKILL.md").is_file() and (inst / "run.sh").is_file() and (inst / "skills").is_dir()
              and (inst / ".env.example").is_file() and not present, "install copies the kit without secrets or state", out(p) + str(present))
        codex = sb.dir / "codex"
        p = sb.run([str(clone / "install.sh"), "--target", str(sb.dir / "skills2"), "--codex"], cwd=clone, CODEX_HOME=str(codex))
        check(p.returncode == 0 and (codex / "skills" / "meta-ads-kit" / "SKILL.md").is_file(), "--codex installs into $CODEX_HOME/skills", out(p))
        # The installed copy works from another directory (paths are $KIT-relative).
        p = sb.run([str(inst / "run.sh"), "winners"], cwd=sb.dir, META_KIT_MODE="mock")
        check(p.returncode == 0 and "UGC Retargeting" in p.stdout, "installed kit runs from any CWD", out(p))
        p = sb.run([str(inst / "run.sh"), "init"], cwd=sb.dir)
        envf = sb.kit_home / ".env"
        check(p.returncode == 0 and envf.is_file() and (envf.stat().st_mode & 0o777) == 0o600 and (sb.kit_home / "ad-config.json").is_file(),
              "run.sh init writes $META_KIT_HOME/.env (0600) and ad-config.json", out(p))
        p = sb.run([str(clone / "uninstall.sh"), "--target", str(target), "--force"], cwd=clone)
        check(p.returncode == 0 and not inst.exists() and envf.is_file(), "uninstall removes the skill but keeps config", out(p))
    finally:
        sb.cleanup()


# ---------------------------------------------------------------- goldens up to date
def eval_build_goldens_check() -> None:
    p = subprocess.run([str(ROOT / "scripts" / "build-goldens.sh"), "--check"], cwd=ROOT, text=True, capture_output=True)
    check(p.returncode == 0, "scripts/build-goldens.sh --check (goldens up to date)", out(p))


def main() -> int:
    for fn in (eval_static, eval_mock_goldens, eval_env_precedence, eval_live_read, eval_pagination, eval_graph_error,
               eval_winners_thresholds_currency, eval_mutation_gating, eval_skill_greps, eval_pixel_scripts,
               eval_stealads, eval_install, eval_build_goldens_check):
        print(f"== {fn.__name__[5:]}")
        try:
            fn()
        except Exception as exc:  # a crash in one group is a failure, not an abort
            check(False, f"{fn.__name__} crashed: {exc!r}")
    print()
    print(f"RESULT: {RESULTS['pass']} passed, {RESULTS['fail']} failed")
    if FAILURES:
        print("Failed:")
        for f in FAILURES:
            print(f"  - {f}")
    return 0 if RESULTS["fail"] == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
