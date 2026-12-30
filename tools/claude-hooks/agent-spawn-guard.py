#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Joe Fernandez
#
# Claude Code PreToolUse hook (matcher Agent): holds the rule in CLAUDE.md,
# Delegating: the main conversation may spawn any agent; a subagent may spawn
# only builder, reviewer and web-fetch (a page-fetching agent), never asking
# for the background, and waits for each report. That is this setup's rule; the starter's CLAUDE.md does not
# carry it, since there only the manager spawns.
#
# Why: a review of session transcripts (2026-12-08) found three spawns by
# domain agents outside the rule, and three runs that started a builder in
# the background, ended their turn to wait for it and handed back unfinished.
# The docs say a subagent under `claude -p` or the Agent SDK waits only for a
# foreground nested subagent (sub-agents, "Let subagents spawn their own
# subagents", read 2026-12-08); that these sessions run that way is a
# Hypothesis the transcripts fit.
#
# How the caller is told apart: a call is from inside a subagent when the hook
# input carries a non-empty agent_id (Claude Code hooks reference, "Common
# input fields", read 2026-12-10: agent_id is "the subagent or in-process
# teammate the hook fires in", so an agent-team teammate is held to the
# subagent rule; not tried here). agent_type alone
# is NOT the test: the main session here runs with --agent manager, so it
# carries agent_type without agent_id. No agent_id means the main thread, which
# may spawn anything, in the background too.
# RELIES ON agent_id BEING PRESENT in a subagent's hook input, per the docs read
# 2026-12-08 for Claude Code 2.1.332. Exercised live on 2.1.332 and 2.1.339
# (2026-12-08): from inside a subagent an Explore spawn and a background
# builder spawn were refused, a foreground builder ran. If a later version's
# subagent input lacks agent_id, this hook passes everything (it fails open on
# that point); tools/check-permissions.sh repeats that probe on every run.
#
# The rule, for a call from inside a subagent:
#   deny if tool_input.subagent_type is not in ALLOWED_TYPES (a missing or
#     empty type is denied too, since it would start a general-purpose agent;
#     so is fork);
#   deny an allowed type when tool_input.run_in_background is present and is
#     anything but false (true, "true", null). A missing flag passes since
#     2026-12-26: see the comment at that test for why, and what it costs.
# ALLOWED_TYPES is the constant below. No environment variable changes it or
# switches the hook off.
#
# Input: the hook JSON on stdin.
#   tool_name not Agent (alias Task accepted): exit 0, no output.
#   No agent_id: exit 0, no output.
#   Otherwise a deny decision on stdout, in the shape agent-file-guard.py
#   prints, exit 0; or no output when the spawn is allowed.
#   Unparseable input: reason on stderr, exit 2, which blocks the call.
#
# Wire it in .claude/settings.json as a PreToolUse hook with matcher "Agent",
# type command, onFailure "block" (Claude Code 2.1.295 or later), command
#   python3 -I "$CLAUDE_PROJECT_DIR/tools/claude-hooks/agent-spawn-guard.py"
# Test: tools/test-agent-spawn-guard.sh
#
# Log: AGENT_SPAWN_GUARD_LOG, set only by a permission check such as
# check-permissions.sh (its spawn-guard probe), appends two lines per Agent
# call and nothing for any other tool: first
#   invoked agent_id=<yes|no> agent_type=<value or -> subagent_type=<value or -> bg=<true|false|missing>
# then `pass` or `deny`. The probe reads the log to see what a real subagent's
# hook input carries, since a missing agent_id makes this hook pass everything.
# Best effort, never blocks; unset means no logging and no change in behaviour.
import json
import os
import sys

ALLOWED_TYPES = ("builder", "reviewer", "web-fetch")


def log(line):
    path = os.environ.get("AGENT_SPAWN_GUARD_LOG")
    if path:
        try:
            with open(path, "a") as fh:
                fh.write(line + "\n")
        except OSError:
            pass


def _val(v):
    return v if isinstance(v, str) and v and " " not in v else "-"


def deny(reason):
    log("deny")
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": reason,
    }}))


def main():
    try:
        data = json.load(sys.stdin)
        if not isinstance(data, dict):
            raise ValueError("hook input is not a JSON object")
    except Exception as e:
        print(f"agent-spawn-guard: cannot parse hook input: {e}", file=sys.stderr)
        return 2
    if data.get("tool_name") not in ("Agent", "Task"):
        return 0
    agent_id = data.get("agent_id")
    ti = data.get("tool_input")
    if not isinstance(ti, dict):
        ti = {}
    bg = ti.get("run_in_background")
    log("invoked agent_id=%s agent_type=%s subagent_type=%s bg=%s" % (
        "yes" if isinstance(agent_id, str) and agent_id else "no",
        _val(data.get("agent_type")), _val(ti.get("subagent_type")),
        "true" if bg is True else "false" if bg is False else "missing"))
    if not (isinstance(agent_id, str) and agent_id):
        log("pass")
        return 0
    st = ti.get("subagent_type")
    if not (isinstance(st, str) and st in ALLOWED_TYPES):
        label = st if isinstance(st, str) and st else "an agent with no subagent_type"
        deny(f"only the manager spawns {label}; send out-of-domain work back up "
             "in your report (CLAUDE.md, Delegating)")
        return 0
    # A MISSING flag passes since 2026-12-26 (Joe, option B, on trial): on
    # 2.1.358 a subagent's Agent tool in an interactive session has no
    # run_in_background field. The model still writes it (as the text "false"
    # in its transcript) and the harness drops it before this hook, so the
    # hook saw it missing and refused every spawn (four that day, the last
    # with "false" already accepted here). Such a spawn runs in the
    # background whatever was asked; whether the parent gets the result is the
    # live test in this script's row of tools/README.md. This does make the
    # hook depend on the default where the field exists (headless runs):
    # true, "true", null and any other value still deny.
    if bg is not False and bg != "false" and "run_in_background" in ti:
        deny(f"spawn {st} without run_in_background, or with it false, and do not "
             "hand back until its report has arrived as a message: a hand-back "
             "before it loses the work (CLAUDE.md, Delegating)")
        return 0
    log("pass")
    return 0


if __name__ == "__main__":
    sys.exit(main())
