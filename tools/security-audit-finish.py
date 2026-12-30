#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Joe Fernandez
"""Finish a security-audit run: hand-backs, findings.json, derived reports.

    python3 -I tools/security-audit-finish.py handback OUT ID=TRANSCRIPT
        [ID=TRANSCRIPT]... [--force]
    python3 -I tools/security-audit-finish.py findings OUT
    python3 -I tools/security-audit-finish.py derive OUT
    python3 -I tools/security-audit-finish.py evidence OUT
    python3 -I tools/security-audit-finish.py consolidate OUT
        [--map MAP.json] [--force]

handback: TRANSCRIPT is a subagent JSONL transcript (one JSON event per
line). The LAST SubagentHandback tool_use block in any event's
message.content list supplies input.message; one surrounding ``` fence
(with or without a language tag) is stripped, the rest is parsed as JSON and
written to OUT/agents/ID/result.json (indent 1). ID must be a canonical
agent id. An existing result.json is never overwritten without --force (the
whole call is refused before anything is written). One summary line per ID:
a hunter (has "units") shows its dispositions and candidate count; a
verifier ({"decision","record"}) its decision and record verdict; a critic
(has "missing_units") its counts and stop. An ID with no hand-back or a
non-JSON one is reported and the rest are still processed; the exit is 1.

findings: builds OUT/findings.json from OUT/candidates.json (fingerprint ->
{verifier, ...}). Each record is the "record" of
OUT/agents/<verifier>/result.json and must carry its fingerprint. When
OUT/record-verifiers.json maps the fingerprint to a Phase 5 id whose
OUT/agents/<id>/result.json exists: decision "verified" keeps the record;
decision "replace" applies the replacement only if its verdict and
fingerprint equal the current ones, else Fail ("material replacement: needs
a fresh verifier"). A bare evidence file name that is a file in
OUT/agents/<verifier>/artifacts/ becomes "agents/<verifier>/artifacts/<name>";
every evidence path starting "agents/" must exist under OUT. Records are
sorted by fingerprint. Prints the counts by verdict, the Phase 5 decision per
record, and the fingerprints with no Phase 5 result (the run is incomplete
while any exist).

derive: writes OUT/FINDINGS-DETAIL.md (confirmed records) and
OUT/NEEDS-VALIDATION.md (needs_validation records) from OUT/findings.json,
with the who-line from candidates.json and record-verifiers.json. The run
date is the date inside run-metadata.json's run_id, else today (UTC); the
profile and part come from run-metadata.json when present.

evidence: a mechanical check of the confirmed verdicts, to run after the
parent has promoted the verifiers' artifacts and before anyone reads the
records. It reads them as findings does (candidates.json, the verifier's
result.json, a Phase 5 replacement) plus run-metadata.json, whose
sandbox_available must be true or false; it writes nothing. A record whose
verdict is confirmed is flagged for
  a  no run behind it: sandbox_available is false (nothing can be confirmed
     then), or neither the verifier's nor its Phase 5 agent's
     OUT/agents/<id>/artifacts/ holds a non-empty regular file. The record
     schema has no method or artifact field, so what a run did is not checked;
  b  a hedge word (HEDGES) and no line that looks like captured output
     (OUTPUT_PREFIXES), and none of those files named in the text as
     artifacts/<name> or given as an evidence[].file;
  c  sandbox runs only: no line starting CONTROL_PREFIX.
The evidence text is evidence[].description, execution.observed_result and
execution.instructions[], split into lines; other fields are not read. One
line per flagged record, then "evidence: N confirmed, K flagged". Exit 0 none
flagged, 3 any flagged, 2 missing or invalid input.

consolidate: the step after the hunters hand back. Reads OUT/coverage-ledger.json
(a list of units). The hunters are the distinct agent_id values of the units
whose status is in_progress; each must have OUT/agents/<id>/result.json with
a "units" list (what handback wrote), else Fail names the missing ones. Each
result unit (coverage_id, checks, candidate_fingerprints, unresolved,
disposition) is folded into the ledger unit with that coverage_id (an unknown
id, one belonging to another agent, or one given twice is a Fail):
local_checks = checks with "artifact" defaulted to null; reviewed_paths = the
sorted union of the checks' reviewed_paths; result_fingerprints = the unit's
fingerprints after the merge map; unresolved; status "candidate" when it has
fingerprints, else the hunter's disposition. OUT/candidates.json is an object
keyed by fingerprint (after the merge map): the first seen becomes
{"verifier","hunter","linked_units","candidate"}; a later one with the same
key is appended to "merged_from" as {"hunter","fingerprint","candidate"} and
its linked units are unioned in (sorted). linked_units are the coverage_ids
of the units, of every hunter that returned a candidate under the key,
listing any fingerprint that maps to the key after the merge map. The
primary entry (the one with "hunter" and "candidate") is the candidate whose
own fingerprint equals the key, whatever order the hunters come in (the first
such when several returned it); the others go to "merged_from". A key with no
such candidate cannot occur (a merge target must be a returned fingerprint);
the first seen would be kept. Hunters are taken in id order.
MAP.json is the parent's judgment, all keys optional:
  {"merge": {"<fingerprint>": "<root fingerprint>"},
   "verifiers": {"<root fingerprint>": "<agent id>"},
   "parent_candidates": [{"linked_units": ["<coverage_id>", ...],
                          "candidate": {... with "fingerprint" ...}}]}
A parent candidate is added with hunter "parent" under its own fingerprint
(the merge map is not applied to it); each linked unit gets the fingerprint
appended to result_fingerprints and status "candidate". A verifier id is the
map's, else "v<N>" where N is the candidate's 1-based place in fingerprint
order; every id must be canonical and no two candidates may share one. Fail
(nothing written): an unknown MAP key; a merge source that no hunter
fingerprint matches; a merge target that no candidate ends up with (not a
fingerprint a hunter or the parent returned, or one the map moves on); a
verifiers key that is not a resulting fingerprint; a linked unit not in the
ledger; a unit listing a fingerprint its hunter returned no candidate for; a
hunter candidate that none of its units lists (after the map); one
fingerprint returned twice by a hunter; a verifier id equal to any ledger
agent_id or to an existing directory under OUT/agents/; a disposition that is
not a string, or, for a unit with no fingerprints, not "covered" or "blocked"
(the statuses the vendored coverage-ledger validator accepts for a
consolidated unit that carries no fingerprint); and malformed input, each
naming the unit or hunter and the field: in the ledger, a unit that is not an
object, a coverage_id that is not a non-empty string, a status that is not a
string, an agent_id that is not a string or null, local_checks,
result_fingerprints, reviewed_paths or unresolved that is not a list when
present (all checked before anything is computed or written); in a result
unit, a check or the map, a field of the wrong type.
Consolidation runs once, over all hunters. Fail (nothing written, with or
without --force) when any ledger unit that is not in_progress already has a
non-empty local_checks or result_fingerprints and an agent_id with an
OUT/agents/<id>/result.json: the ledger is already consolidated. (A unit the
parent filled in itself, with no result.json for its owner, is ordinary
input.) To redo it, set every hunter unit back to in_progress with
those fields (and reviewed_paths and unresolved) emptied, or fold the
leftover unit by hand. If verifiers have run (directories under agents/ for
their ids), the map must give fresh verifier ids: an id that already has a
directory is refused.
A second guard does not depend on agents/ or agent_id: when OUT/candidates.json
exists (so --force is in play) it must be an object, and every key in it must
be a candidate this run would write, else Fail (nothing written, with or
without --force), naming the keys that would vanish. Clearing agent_id or
moving agents/<id> away therefore does not reopen a consolidated ledger. After
a full reset the rerun rebuilds every key and passes with --force.
A hunter's "uncovered" entries are not turned into units (their canonical
refs are the parent's call): each is printed as hunter, surface, boundary
under "uncovered, for the parent to seed". Each hunter's "hardening" notes go
to OUT/hardening.md ("- **<hunter>**: <note>" under a heading); with none the
file is not written. Refused, nothing written, when OUT/candidates.json or
OUT/hardening.md exists, unless --force. --force means one thing: overwrite
those files on a ledger that has not been consolidated; with no hardening
notes it also removes an existing hardening.md (and says so). It does not
lift the already-consolidated refusal, and does not merge with the files it
overwrites. The ledger is written sorted by
coverage_id, last. Prints the candidates (verifier, linked-unit count), the
merged pairs, the hardening count, units by status, a "STILL IN PROGRESS"
line per unit left in_progress (a warning, exit stays 0), and the reminder to
run tools/security-audit-run.sh validate OUT.

Exit 0 done, 1 missing or invalid input or a refusal, 2 usage. evidence differs:
2 is also missing or invalid input, and 3 is a flagged verdict.
Standard library only.
"""

import datetime
import json
import os
import re
import sys
import tempfile
from pathlib import Path

AGENT_ID = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
WIN_DEVICES = {"con", "prn", "aux", "nul"} | {f"com{i}" for i in range(1, 10)} | {
    f"lpt{i}" for i in range(1, 10)}
USAGE = ("usage: security-audit-finish.py handback OUT ID=TRANSCRIPT "
         "[ID=TRANSCRIPT]... [--force]\n"
         "       security-audit-finish.py findings OUT\n"
         "       security-audit-finish.py derive OUT\n"
         "       security-audit-finish.py evidence OUT\n"
         "       security-audit-finish.py consolidate OUT [--map MAP.json] [--force]")
MODES = ("handback", "findings", "derive", "evidence", "consolidate")

# The three rules, by the letter evidence prints.
RULE_NO_RUN = "a"  # no sandbox, or no promoted artifact behind a confirmed verdict
RULE_HEDGED = "b"  # a hedge word and nothing that looks like captured output
RULE_NO_CONTROL = "c"  # sandbox run with no control line
# Rule b: words that mark reasoning rather than observation, matched whole.
HEDGES = ("should", "probably", "likely", "presumably", "would", "appears to",
          "seems to", "I expect", "in theory")
HEDGE = re.compile(r"\b(?:" + "|".join(h.replace(" ", r"\s+") for h in HEDGES) + r")\b",
                   re.IGNORECASE)
# Rule b: a line starting with one of these is captured output (prompt or fence).
OUTPUT_PREFIXES = ("$ ", ">>> ", "```")
# Rule c: how the verifier brief has the control run labelled.
CONTROL_PREFIX = "control:"
FLAGGED = 3  # evidence's exit code when any confirmed verdict is flagged


class Fail(Exception):
    """Exit 1: missing or invalid input, or a refusal."""


# ---------------------------------------------------------------- reading

def read_json(path):
    try:
        text = Path(path).read_text(encoding="utf-8")
    except OSError as e:
        raise Fail(f"missing input: {path} ({e.strerror})")
    try:
        return json.loads(text)
    except ValueError as e:
        raise Fail(f"invalid JSON in {path}: {e}")


def check_agent_id(value, what):
    if (not isinstance(value, str) or not AGENT_ID.match(value)
            or value in WIN_DEVICES):
        raise Fail(f"{what} is not a canonical agent id: {value!r}")
    return value


def write_json(path, obj):
    """Write atomically: a temp file in the same directory, then rename."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".tmp-", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(obj, f, indent=1, ensure_ascii=False)
            f.write("\n")
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def write_text(path, text):
    """Write atomically, like write_json."""
    path = Path(path)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".tmp-", suffix=".md")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def load_object(path, what):
    obj = read_json(path)
    if not isinstance(obj, dict):
        raise Fail(f"{path} is not an object ({what})")
    return obj


# --------------------------------------------------------------- handback

def last_handback(transcript):
    """The message of the last SubagentHandback tool_use block, or None."""
    try:
        fh = open(transcript, encoding="utf-8")
    except OSError as e:
        raise Fail(f"missing input: {transcript} ({e.strerror})")
    msg = None
    with fh:
        for line in fh:
            try:
                ev = json.loads(line)
            except ValueError:
                continue
            content = (ev.get("message") or {}).get("content") if isinstance(ev, dict) else None
            if not isinstance(content, list):
                continue
            for b in content:
                if (isinstance(b, dict) and b.get("type") == "tool_use"
                        and b.get("name") == "SubagentHandback"):
                    inp = b.get("input")
                    m = inp.get("message") if isinstance(inp, dict) else None
                    if isinstance(m, str):
                        msg = m
    return msg


def strip_fence(text):
    s = text.strip()
    if s.startswith("```"):
        lines = s.split("\n")
        lines = lines[1:]
        if lines and lines[-1].strip() == "```":
            lines = lines[:-1]
        s = "\n".join(lines)
    return s


def summarize(aid, r):
    if "units" in r:
        units = r["units"] if isinstance(r["units"], list) else []
        disp = [u.get("disposition") if isinstance(u, dict) else None for u in units]
        cands = r.get("candidates")
        return f"{aid}: hunter dispositions {disp} candidates {len(cands) if isinstance(cands, list) else 0}"
    if "decision" in r and "record" in r:
        rec = r["record"] if isinstance(r["record"], dict) else {}
        return f"{aid}: verifier decision {r['decision']} record verdict {rec.get('verdict', '-')}"
    if "missing_units" in r:
        def n(k):
            v = r.get(k)
            return len(v) if isinstance(v, (list, dict)) else 0
        return (f"{aid}: critic missing_units {n('missing_units')} reassign_ids {n('reassign_ids')} "
                f"resolved_prior_leads {n('resolved_prior_leads')} stop {r.get('stop')}")
    return f"{aid}: result with keys {sorted(r)}"


def cmd_handback(out, pairs, force):
    items = []
    seen = set()
    for pair in pairs:
        if "=" not in pair:
            raise Fail(f"not ID=TRANSCRIPT: {pair!r}")
        aid, transcript = pair.split("=", 1)
        check_agent_id(aid, "hand-back ID")
        if aid in seen:
            raise Fail(f"hand-back ID given twice: {aid}")
        seen.add(aid)
        dest = out / "agents" / aid / "result.json"
        if dest.exists() and not force:
            raise Fail(f"{dest} exists; pass --force to overwrite")
        items.append((aid, transcript, dest))
    bad = 0
    for aid, transcript, dest in items:
        msg = last_handback(transcript)
        if msg is None:
            print(f"{aid}: NO HANDBACK in {transcript}")
            bad += 1
            continue
        try:
            r = json.loads(strip_fence(msg))
        except ValueError as e:
            print(f"{aid}: NOT JSON ({e})")
            bad += 1
            continue
        if not isinstance(r, dict):
            print(f"{aid}: NOT JSON (hand-back is not an object)")
            bad += 1
            continue
        write_json(dest, r)
        print(summarize(aid, r))
    if bad:
        raise Fail(f"{bad} of {len(items)} hand-backs missing or not JSON")


# --------------------------------------------------------------- findings

def fix_evidence(out, rec, verifier):
    art = out / "agents" / verifier / "artifacts"
    fixes = []
    ev = rec.get("evidence", [])
    if not isinstance(ev, list):
        raise Fail(f"record {rec.get('fingerprint')}: evidence is not a list")
    for e in ev:
        if not isinstance(e, dict) or not isinstance(e.get("file"), str):
            continue
        f = e["file"]
        if "/" not in f and "\\" not in f and (art / f).is_file():
            e["file"] = f = f"agents/{verifier}/artifacts/{f}"
            fixes.append(f)
        if f.startswith("agents/"):
            p = os.path.normpath(f)
            if p.startswith("..") or not os.path.isfile(out / p):
                raise Fail(f"record {rec.get('fingerprint')}: evidence path {f} "
                           f"does not exist under {out}")
    return fixes


def verdict_records(out):
    """(fingerprint, verifier, Phase 5 id or None, "<id> <decision>" or None,
    record) per candidate in fingerprint order, Phase 5 replacements applied.
    A None decision means no Phase 5 result."""
    cands = load_object(out / "candidates.json", "fingerprint -> candidate")
    rv_path = out / "record-verifiers.json"
    rv = load_object(rv_path, "fingerprint -> agent id") if rv_path.exists() else {}
    for fp in rv:
        if fp not in cands:
            raise Fail(f"record-verifiers.json maps {fp}, which is not in candidates.json")
    for fp in sorted(cands):
        c = cands[fp]
        v = c.get("verifier") if isinstance(c, dict) else None
        check_agent_id(v, f"candidates.json[{fp}].verifier")
        res = load_object(out / "agents" / v / "result.json", "verifier result")
        rec = res.get("record")
        if not isinstance(rec, dict):
            raise Fail(f"agents/{v}/result.json has no record")
        if rec.get("fingerprint") != fp:
            raise Fail(f"agents/{v}/result.json: record fingerprint "
                       f"{rec.get('fingerprint')!r} is not {fp!r}")
        pid = rv.get(fp)
        p5 = None
        decision = None
        if pid is not None:
            check_agent_id(pid, f"record-verifiers.json[{fp}]")
            p5path = out / "agents" / pid / "result.json"
            if p5path.exists():
                p5 = load_object(p5path, "Phase 5 result")
        if p5 is not None:
            d = p5.get("decision")
            if d == "verified":
                if p5.get("fingerprint", fp) != fp:
                    raise Fail(f"{pid}: verified {p5.get('fingerprint')!r}, expected {fp!r}")
            elif d == "replace":
                new = p5.get("record")
                if not isinstance(new, dict):
                    raise Fail(f"{pid}: replace has no record")
                if new.get("verdict") != rec.get("verdict") or new.get("fingerprint") != fp:
                    raise Fail(f"material replacement: needs a fresh verifier "
                               f"({fp}: {pid} changes verdict {rec.get('verdict')!r} -> "
                               f"{new.get('verdict')!r} or fingerprint {new.get('fingerprint')!r})")
                rec = new
            else:
                raise Fail(f"{pid}: unknown Phase 5 decision {d!r}")
            decision = f"{pid} {d}"
        yield fp, v, pid if decision else None, decision, rec


def cmd_findings(out):
    records, decisions, missing, fixes = [], {}, [], 0
    for fp, v, _, decision, rec in verdict_records(out):
        if decision is None:
            missing.append(fp)
        else:
            decisions[fp] = decision
        fixes += len(fix_evidence(out, rec, v))
        records.append(rec)
    write_json(out / "findings.json", records)
    counts = {}
    for r in records:
        counts[r.get("verdict")] = counts.get(r.get("verdict"), 0) + 1
    print(f"{len(records)} records: " + ", ".join(f"{k} {n}" for k, n in sorted(counts.items(), key=str)))
    print(f"evidence paths fixed: {fixes}")
    for fp in sorted(decisions):
        print(f"phase 5: {fp}: {decisions[fp]}")
    if missing:
        mp = out / "run-metadata.json"
        prof = (load_object(mp, "run metadata") if mp.exists() else {}).get("profile")
        if prof == "quick":
            # VALIDATION-AND-REPORTING.md: under quick, Phase 3 and Phase 5
            # merge; the Phase 3 verifier's record is the final one.
            print("quick profile: Phase 5 merged into Phase 3 for: " + ", ".join(missing))
        else:
            print("No Phase 5 result for: " + ", ".join(missing))
            print("These make the run incomplete.")


# ----------------------------------------------------------------- derive

def run_date(out):
    p = out / "run-metadata.json"
    meta = load_object(p, "run metadata") if p.exists() else {}
    m = re.search(r"\d{4}-\d{2}-\d{2}", str(meta.get("run_id") or ""))
    date = m.group(0) if m else datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d")
    return date, meta


def cmd_derive(out):
    F = read_json(out / "findings.json")
    if not isinstance(F, list):
        raise Fail("findings.json is not an array of records")
    c = load_object(out / "candidates.json", "fingerprint -> candidate")
    rvp = out / "record-verifiers.json"
    rv = load_object(rvp, "fingerprint -> agent id") if rvp.exists() else {}
    date, meta = run_date(out)
    profile = meta.get("profile") or "standard"
    part = meta.get("part") or "(part not recorded)"

    def tr(r):
        return "\n".join(f"{i}. `{t['file']}:{t['line']}` ({t['kind']}, {t['scope']}): {t['description']}"
                         for i, t in enumerate(r["trace"], 1))

    def ev(r):
        return "\n".join(f"- `{e['file']}:{e['line']}`: {e['description']}" for e in r["evidence"])

    def who(fp):
        cf = c.get(fp)
        if not isinstance(cf, dict):
            raise Fail(f"candidates.json has no {fp}")
        s = f"Hunter {cf['hunter']}; Phase 3 verifier {cf['verifier']}"
        if cf.get("attempts"):
            s += f" (earlier attempt {', '.join(a['verifier'] for a in cf['attempts'])} archived)"
        if profile == "quick" and fp not in rv:
            return s + " (quick: Phase 5 merged into Phase 3)."
        return s + f"; Phase 5 {rv.get(fp, 'not run (budget)')}."

    try:
        d = [f"# Findings detail, {date} {profile} run\n",
             "Derived from `findings.json`; the JSON is authoritative. Paths are relative to "
             f"`{part}`. Artifacts are under `agents/<id>/artifacts/` beside this file.\n"]
        for r in [x for x in F if x.get("verdict") == "confirmed"]:
            s = r["severity"]
            d += [f"\n## {r['title']}\n",
                  f"Fingerprint `{r['fingerprint']}`. Severity: likelihood {s['likelihood']['score']}, "
                  f"impact {s['impact']['score']}, overall **{s['overall_severity']}**. "
                  f"Confidence {r['confidence']['score']}. {who(r['fingerprint'])}\n",
                  r["description"] + "\n",
                  "**Root cause.** " + r["root_cause"] + "\n",
                  "**Intended behaviour.** " + r["intended_behavior"] + "\n",
                  "**Trace**\n\n" + tr(r) + "\n",
                  "**Evidence**\n\n" + ev(r) + "\n",
                  "**Observed result.** " + r["execution"]["observed_result"] + "\n",
                  "**Conditions.** " + " ".join(f"{x['kind']}: {x['description']}" for x in r["conditions"]) + "\n",
                  "**Remediation.** " + r["remediation"]["strategy"] + "\n",
                  f"**Severity reasons.** Likelihood: {s['likelihood']['reason']} "
                  f"Impact: {s['impact']['reason']}\n"]
        n = [f"# Needs validation, {date} {profile} run\n",
             "Derived from `findings.json`. No severity is assigned to these records. Local steps run "
             "in the sandbox (`tools/security-audit-sandbox.sh`); owner checks are observations, "
             "never audit traffic against the deployment.\n"]
        for r in [x for x in F if x.get("verdict") == "needs_validation"]:
            vp = r.get("validation_plan") or {}
            n += [f"\n## {r['title']}\n",
                  f"Fingerprint `{r['fingerprint']}`. {who(r['fingerprint'])}\n",
                  r["description"] + "\n",
                  "**Claimed root cause.** " + r["claimed_root_cause"] + "\n",
                  "**Trace**\n\n" + tr(r) + "\n",
                  "**Evidence**\n\n" + ev(r) + "\n",
                  "**Blockers**\n\n" + "\n".join("- " + b for b in r["blockers"]) + "\n"]
            if vp.get("local"):
                n.append("**Local step.** " + vp["local"] + "\n")
            if vp.get("deployment"):
                n.append("**Owner check.** " + vp["deployment"] + "\n")
    except (KeyError, TypeError) as e:
        raise Fail(f"findings.json: a record lacks or mistypes the field {e}")
    (out / "FINDINGS-DETAIL.md").write_text("\n".join(d), encoding="utf-8")
    (out / "NEEDS-VALIDATION.md").write_text("\n".join(n), encoding="utf-8")
    print(f"wrote {out / 'FINDINGS-DETAIL.md'} and {out / 'NEEDS-VALIDATION.md'}")


# --------------------------------------------------------------- evidence

def artifact_names(out, agents):
    """Names of the non-empty regular files in the agents' artifacts/."""
    names = set()
    for a in agents:
        d = out / "agents" / a / "artifacts"
        if not d.is_dir() or d.is_symlink():
            continue
        for p in d.rglob("*"):
            if p.is_file() and not p.is_symlink() and p.stat().st_size:
                names.add(p.relative_to(d).as_posix())
    return names


def evidence_lines(fp, rec):
    ev = rec.get("evidence")
    ex = rec.get("execution") or {}
    ins = (ex.get("instructions") or []) if isinstance(ex, dict) else None
    if (not isinstance(ev, list) or not all(isinstance(e, dict) for e in ev)
            or not isinstance(ins, list)):
        raise Fail(f"record {fp}: evidence or execution is mistyped")
    texts = [e.get("description") for e in ev] + [ex.get("observed_result")] + ins
    return [ln.strip() for t in texts if isinstance(t, str) for ln in t.splitlines()]


def cites_artifact(rec, agents, names):
    """Whether an evidence entry's file is one of those artifacts, by bare name
    (what findings rewrites) or by its agents/<id>/artifacts/ path."""
    paths = set(names) | {f"agents/{a}/artifacts/{n}" for a in agents for n in names}
    return any(isinstance(e.get("file"), str) and e["file"] in paths for e in rec["evidence"])


def cmd_evidence(out):
    sandbox = load_object(out / "run-metadata.json", "run metadata").get("sandbox_available")
    if not isinstance(sandbox, bool):
        raise Fail("run-metadata.json: 'sandbox_available' must be true or false")
    confirmed, flagged = 0, []
    for fp, v, pid, _, rec in verdict_records(out):
        if rec.get("verdict") != "confirmed":
            continue
        confirmed += 1
        agents = [v] + ([pid] if pid else [])
        arts = artifact_names(out, agents)
        lines = evidence_lines(fp, rec)
        text = "\n".join(lines)
        letters, note = [], ""
        if not sandbox or not arts:
            letters.append(RULE_NO_RUN)
        hedge = HEDGE.search(text)
        if (hedge and not any(ln.startswith(OUTPUT_PREFIXES) for ln in lines)
                and not any(f"artifacts/{n}" in text for n in arts)
                and not cites_artifact(rec, agents, arts)):
            letters.append(RULE_HEDGED)
            note = f" (hedge: {' '.join(hedge.group(0).split())})"
        if sandbox and not any(ln.lower().startswith(CONTROL_PREFIX) for ln in lines):
            letters.append(RULE_NO_CONTROL)
        if letters:
            flagged.append(f"{fp} ({v}): {','.join(letters)}{note}")
    for line in flagged:
        print(line)
    print(f"evidence: {confirmed} confirmed, {len(flagged)} flagged")
    return FLAGGED if flagged else 0


# ------------------------------------------------------------ consolidate

MAP_KEYS = {"merge", "verifiers", "parent_candidates"}
HARDENING_HEAD = ("# Hardening notes (as handed back; the parent reads each "
                  "against the source before relaying)")


def load_map(path):
    if path is None:
        return {}, {}, []
    m = load_object(path, "consolidation map")
    unknown = sorted(set(m) - MAP_KEYS)
    if unknown:
        raise Fail(f"{path}: unknown keys {unknown}")
    merge = m.get("merge", {})
    ver = m.get("verifiers", {})
    parents = m.get("parent_candidates", [])
    for what, v in (("merge", merge), ("verifiers", ver)):
        if not isinstance(v, dict) or not all(isinstance(x, str) for x in v.values()):
            raise Fail(f"{path}: {what} is not an object of strings")
    if not isinstance(parents, list):
        raise Fail(f"{path}: parent_candidates is not a list")
    for i, pc in enumerate(parents):
        c = pc.get("candidate") if isinstance(pc, dict) else None
        lu = pc.get("linked_units") if isinstance(pc, dict) else None
        if (not isinstance(c, dict) or not isinstance(c.get("fingerprint"), str)
                or not isinstance(lu, list) or not all(isinstance(x, str) for x in lu)):
            raise Fail(f"{path}: parent_candidates[{i}] needs linked_units (a list of "
                       f"coverage ids) and a candidate with a fingerprint")
    return merge, ver, parents


def str_list(v, what):
    if v is None:
        return []
    if not isinstance(v, list) or not all(isinstance(x, str) for x in v):
        raise Fail(f"{what} is not a list of strings")
    return v


# The statuses a consolidated hunter unit may take, from STATUSES in
# tools/security-audit-skill/validate-coverage-ledger.cjs. A unit with
# fingerprints becomes "candidate" here; "covered" and "blocked" are the other
# two that require an owner and evidence. The rest ("planned",
# "not_applicable", "out_of_scope", "deferred") need the unit unassigned, and
# "in_progress" needs it empty. A unit with no fingerprints takes its
# disposition, so the disposition must be one of these two.
DISPOSITIONS = ("covered", "blocked")


def cmd_consolidate(out, map_path, force):
    cands_path, hard_path = out / "candidates.json", out / "hardening.md"
    merge, verifiers, parents = load_map(map_path)
    ledger_path = out / "coverage-ledger.json"
    ledger = read_json(ledger_path)
    if not isinstance(ledger, list):
        raise Fail(f"{ledger_path} is not a list of units")
    by = {}
    for i, u in enumerate(ledger):
        if not isinstance(u, dict):
            raise Fail(f"{ledger_path}: unit {i} is not an object")
        cid = u.get("coverage_id")
        if not isinstance(cid, str) or not cid:
            raise Fail(f"{ledger_path}: unit {i}: coverage_id is not a non-empty string")
        if cid in by:
            raise Fail(f"{ledger_path}: coverage_id twice: {cid}")
        if not isinstance(u.get("status"), str):
            raise Fail(f"{ledger_path}: unit {cid}: status is not a string")
        if u.get("agent_id") is not None and not isinstance(u["agent_id"], str):
            raise Fail(f"{ledger_path}: unit {cid}: agent_id is not a string or null")
        for key in ("local_checks", "result_fingerprints", "reviewed_paths", "unresolved"):
            if key in u and not isinstance(u[key], list):
                raise Fail(f"{ledger_path}: unit {cid}: {key} is not a list")
        by[cid] = u
    # Evidence on a unit owned by an agent that has handed back (has a
    # result.json) and is no longer in_progress means that hunter was folded
    # already. A unit the parent filled in itself has no result.json and is
    # ordinary input.
    def handed_back(a):
        return (isinstance(a, str) and AGENT_ID.match(a) and a not in WIN_DEVICES
                and (out / "agents" / a / "result.json").is_file())

    done = [u["coverage_id"] for u in ledger if u.get("status") != "in_progress"
            and handed_back(u.get("agent_id"))
            and (u.get("local_checks") or u.get("result_fingerprints"))]
    if done:
        raise Fail(f"{ledger_path} is already consolidated (not in_progress, yet with "
                   f"local_checks or result_fingerprints: {', '.join(done[:5])}"
                   f"{', ...' if len(done) > 5 else ''}); to redo it, set every hunter "
                   f"unit back to in_progress with local_checks, result_fingerprints, "
                   f"reviewed_paths and unresolved emptied, or fold the leftover unit by hand")
    if not force:
        for p in (cands_path, hard_path):
            if p.exists():
                raise Fail(f"{p} exists; pass --force to overwrite")
    # What an earlier run wrote: kept to check that this run loses none of it.
    prior = None
    if cands_path.exists():
        try:
            prior = json.loads(cands_path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as e:
            raise Fail(f"{cands_path} cannot be read ({e}); remove it by hand to go on")
        if not isinstance(prior, dict):
            raise Fail(f"{cands_path} is not an object; remove it by hand to go on")
    hunters = sorted({u.get("agent_id") for u in ledger if u.get("status") == "in_progress"}
                     - {None})
    if not hunters:
        raise Fail(f"{ledger_path}: no in_progress unit has an agent_id; nothing to consolidate")
    for h in hunters:
        check_agent_id(h, "ledger agent_id")
    missing = [h for h in hunters if not (out / "agents" / h / "result.json").is_file()]
    if missing:
        raise Fail("no agents/<id>/result.json for: " + ", ".join(missing))
    results = {}
    for h in hunters:
        r = load_object(out / "agents" / h / "result.json", "hunter result")
        if not isinstance(r.get("units"), list):
            raise Fail(f"agents/{h}/result.json has no units list")
        results[h] = r

    def mapped(fp):
        return merge.get(fp, fp)

    def opt_list(r, h, key, what):
        v = r.get(key)
        v = [] if v is None else v
        if not isinstance(v, list):
            raise Fail(f"agents/{h}/result.json: {key} is not {what}")
        return v

    groups, hard, uncovered, seen_units, used_merge = {}, [], [], set(), set()
    all_raw = set()
    parent_fps = {pc["candidate"]["fingerprint"] for pc in parents}
    for h in hunters:
        r = results[h]
        raw_by_unit = {}
        for x in r["units"]:
            if not isinstance(x, dict):
                raise Fail(f"{h}: a result unit is not an object")
            cid = x.get("coverage_id")
            if not isinstance(cid, str):
                raise Fail(f"{h}: a result unit's coverage_id is not a string: {cid!r}")
            u = by.get(cid)
            if u is None:
                raise Fail(f"{h}: result unit {cid!r} is not in the ledger")
            if u.get("agent_id") != h:
                raise Fail(f"{h}: result unit {cid} belongs to {u.get('agent_id')!r} in the ledger")
            if cid in seen_units:
                raise Fail(f"result unit {cid} returned twice")
            seen_units.add(cid)
            checks = x.get("checks")
            if not isinstance(checks, list) or not all(isinstance(c, dict) for c in checks):
                raise Fail(f"{h}: unit {cid}: checks is not a list of objects")
            checks = [{**c, "artifact": c.get("artifact")} for c in checks]
            paths = set()
            for c in checks:
                paths.update(str_list(c.get("reviewed_paths"), f"{h}: unit {cid}: reviewed_paths"))
            raw = str_list(x.get("candidate_fingerprints"), f"{h}: unit {cid}: candidate_fingerprints")
            unresolved = str_list(x.get("unresolved"), f"{h}: unit {cid}: unresolved")
            raw_by_unit[cid] = raw
            used_merge.update(f for f in raw if f in merge)
            fps = list(dict.fromkeys(mapped(f) for f in raw))
            disp = x.get("disposition")
            if disp is not None and not isinstance(disp, str):
                raise Fail(f"{h}: unit {cid}: disposition is not a string: {disp!r}")
            if not fps and disp not in DISPOSITIONS:
                raise Fail(f"{h}: unit {cid} has no fingerprints and its disposition "
                           f"{disp!r} is not one of {', '.join(DISPOSITIONS)}")
            u["local_checks"] = checks
            u["reviewed_paths"] = sorted(paths)
            u["result_fingerprints"] = fps
            u["unresolved"] = unresolved
            u["status"] = "candidate" if fps else disp
        returned = set()
        listed = {mapped(f) for raw in raw_by_unit.values() for f in raw}
        for c in opt_list(r, h, "candidates", "a list"):
            if not isinstance(c, dict) or not isinstance(c.get("fingerprint"), str):
                raise Fail(f"{h}: a candidate is not an object with a string fingerprint")
            if c["fingerprint"] in returned:
                raise Fail(f"{h}: fingerprint {c['fingerprint']} returned twice")
            returned.add(c["fingerprint"])
            all_raw.add(c["fingerprint"])
            if c["fingerprint"] in merge:
                used_merge.add(c["fingerprint"])
            fp = mapped(c["fingerprint"])
            if fp not in listed:
                raise Fail(f"{h}: candidate {c['fingerprint']} is listed by no unit of {h}")
            linked = [cid for cid, raw in raw_by_unit.items() if fp in [mapped(f) for f in raw]]
            groups.setdefault(fp, []).append((h, c, linked))
        for cid, raw in raw_by_unit.items():
            for f in raw:
                if f not in returned:
                    raise Fail(f"{h}: unit {cid} lists fingerprint {f} "
                               f"but {h} returned no candidate with it")
        notes = opt_list(r, h, "hardening", "a list of strings")
        if not all(isinstance(n, str) for n in notes):
            raise Fail(f"agents/{h}/result.json: hardening is not a list of strings")
        hard += [(h, n) for n in notes]
        unc = opt_list(r, h, "uncovered", "a list of objects")
        if not all(isinstance(d, dict) for d in unc):
            raise Fail(f"agents/{h}/result.json: uncovered is not a list of objects")
        uncovered += [(h, d.get("surface"), d.get("boundary")) for d in unc]
    # One entry per key. The primary is the candidate whose own fingerprint is
    # the key, whatever order the hunters came in (the first such if several
    # hunters returned it); the rest go to merged_from in the order seen. A
    # key with no such candidate keeps the first seen. The target check below
    # makes that unreachable: a merge target must be a returned fingerprint
    # and every other key is a returned fingerprint itself.
    cands = {}
    for fp, group in groups.items():
        i = next((k for k, g in enumerate(group) if g[1]["fingerprint"] == fp), 0)
        e = {"verifier": None, "hunter": group[i][0],
             "linked_units": sorted({cid for g in group for cid in g[2]}),
             "candidate": group[i][1]}
        rest = [g for k, g in enumerate(group) if k != i]
        if rest:
            e["merged_from"] = [{"hunter": g[0], "fingerprint": g[1]["fingerprint"],
                                 "candidate": g[1]} for g in rest]
        cands[fp] = e
    stale = sorted(set(merge) - used_merge)
    if stale:
        raise Fail(f"merge sources that no hunter fingerprint matches: {stale}")
    for pc in parents:
        c = pc["candidate"]
        fp = c["fingerprint"]
        if fp in cands:
            raise Fail(f"parent candidate {fp} has the same fingerprint as another candidate")
        for cid in pc["linked_units"]:
            u = by.get(cid)
            if u is None:
                raise Fail(f"parent candidate {fp}: linked unit {cid!r} is not in the ledger")
            rf = u.setdefault("result_fingerprints", [])
            if fp not in rf:
                rf.append(fp)
            u["status"] = "candidate"
        cands[fp] = {"verifier": None, "hunter": "parent",
                     "linked_units": sorted(set(pc["linked_units"])), "candidate": c}
    # A target must be a fingerprint some candidate really ends up with: one a
    # hunter returned (and the map does not move on) or a parent candidate's.
    # Else a typo in a target would silently rename the candidate.
    for m, t in sorted(merge.items()):
        if t in merge or t not in cands or (t not in all_raw and t not in parent_fps):
            raise Fail(f"merge target {t} (from {m}) is not the fingerprint of any candidate")
    for fp in verifiers:
        if fp not in cands:
            raise Fail(f"verifiers key {fp} is not a resulting candidate fingerprint")
    taken = {}
    owners = {u["agent_id"] for u in ledger if u.get("agent_id") is not None}
    for n, fp in enumerate(sorted(cands), 1):
        v = check_agent_id(verifiers.get(fp, f"v{n}"), f"verifier of {fp}")
        if v in owners or (out / "agents" / v).exists():
            raise Fail(f"verifier {v} (for {fp}) is a ledger agent_id or has a "
                       f"directory under agents/")
        if v in taken:
            raise Fail(f"verifier {v} is given to both {taken[v]} and {fp}")
        taken[v] = fp
        cands[fp]["verifier"] = v

    # Consolidation runs once. An earlier candidates.json is the record of it:
    # this run must rebuild every key in it, whatever agents/ and agent_id say.
    if prior is not None:
        vanish = sorted(set(prior) - set(cands))
        if vanish:
            raise Fail(f"{cands_path} holds candidates this run would not write: "
                       f"{', '.join(vanish[:5])}{', ...' if len(vanish) > 5 else ''}. "
                       f"Consolidation runs once; to redo it, reset every hunter unit to "
                       f"in_progress with local_checks, result_fingerprints, reviewed_paths "
                       f"and unresolved emptied, so the rerun rebuilds every candidate")

    ledger.sort(key=lambda u: u["coverage_id"])
    removed = False
    if hard:
        write_text(hard_path, HARDENING_HEAD + "\n\n"
                   + "\n".join(f"- **{h}**: {n}" for h, n in hard) + "\n")
    elif hard_path.exists():
        hard_path.unlink()  # only reachable with --force: a stale file from an earlier run
        removed = True
    write_json(cands_path, {fp: cands[fp] for fp in sorted(cands)})
    write_json(ledger_path, ledger)

    print(f"{len(cands)} candidates:")
    for fp in sorted(cands):
        e = cands[fp]
        print(f"  {fp}: verifier {e['verifier']}, hunter {e['hunter']}, "
              f"{len(e['linked_units'])} linked units")
    for fp in sorted(cands):
        for mf in cands[fp].get("merged_from", []):
            print(f"merged: {mf['fingerprint']} ({mf['hunter']}) into {fp}")
    tail = f" -> {hard_path}" if hard else " (no file written)"
    if removed:
        tail += f"; removed the existing {hard_path}"
    print(f"hardening notes: {len(hard)}{tail}")
    counts = {}
    for u in ledger:
        counts[u["status"]] = counts.get(u["status"], 0) + 1
    print("units by status: " + ", ".join(f"{k} {n}" for k, n in sorted(counts.items())))
    for u in ledger:
        if u.get("status") == "in_progress":
            print(f"STILL IN PROGRESS: {u['coverage_id']} (agent {u.get('agent_id')})")
    if uncovered:
        print("uncovered, for the parent to seed:")
        for h, s, b in uncovered:
            print(f"  {h} | surface: {s} | boundary: {b}")
    print(f"next: tools/security-audit-run.sh validate {out}")


# ------------------------------------------------------------------- main

def main(argv):
    args = argv[1:]
    force = False
    map_path = None
    pos = []
    it = iter(args)
    for a in it:
        if a == "--force":
            force = True
        elif a == "--map":
            map_path = next(it, None)
            if map_path is None:
                return usage()
        elif a.startswith("-"):
            return usage()
        else:
            pos.append(a)
    if len(pos) < 2 or pos[0] not in MODES:
        return usage()
    mode, out = pos[0], Path(pos[1])
    if force and mode not in ("handback", "consolidate"):
        return usage()
    if map_path is not None and mode != "consolidate":
        return usage()
    if mode == "handback" and len(pos) < 3:
        return usage()
    if mode != "handback" and len(pos) != 2:
        return usage()
    try:
        if not out.is_dir():
            raise Fail(f"missing input: OUT directory {out}")
        if mode == "handback":
            cmd_handback(out, pos[2:], force)
        elif mode == "consolidate":
            cmd_consolidate(out, map_path, force)
        elif mode == "evidence":
            return cmd_evidence(out)
        elif mode == "findings":
            cmd_findings(out)
        else:
            cmd_derive(out)
    except Fail as e:
        print(f"security-audit-finish: {e}", file=sys.stderr)
        return 2 if mode == "evidence" else 1
    return 0


def usage():
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
