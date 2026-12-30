#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Joe Fernandez
#
# Warns about a Claude Code instruction file in the repo tree that is not
# ours (not tracked by the repo at ROOT) and not excluded from loading by a
# claudeMdExcludes glob in .claude/settings.json. Claude Code loads a
# CLAUDE.md in a subdirectory when a file beside it is read, gitignored or
# not, so a third-party checkout's file becomes instructions.
#
#   python3 -I tools/check-instruction-files.py [--root DIR] [--settings FILE]
#
# Prints "uncovered PATH" (relative to ROOT, sorted) per file, then always
# "summary found=N ours=N excluded=N uncovered=N". A directory it cannot
# read may hold an instruction file, so each one is named on stderr as
# "error: could not check DIR: reason" (the findings for the rest are still
# printed). Exit 0 none uncovered, 1 some, 2 error (one "error: ..." line on
# stderr, or one per unread directory; 2 wins over 1).
import argparse
import json
import os
import re
import subprocess
import sys

INSTR_NAMES = ("CLAUDE.md", "CLAUDE.local.md")


class Err(Exception):
    pass


def glob_to_regex(glob):
    out, i = [], 0
    while i < len(glob):
        if glob.startswith("**/", i):
            out.append("(?:.*/)?")
            i += 3
        elif glob.startswith("**", i):
            out.append(".*")
            i += 2
        elif glob[i] == "*":
            out.append("[^/]*")
            i += 1
        elif glob[i] == "?":
            out.append("[^/]")
            i += 1
        else:
            out.append(re.escape(glob[i]))
            i += 1
    return re.compile("".join(out) + r"\Z", re.DOTALL)


def is_instruction(rel_dir, name):
    if name in INSTR_NAMES:
        return True
    if name.endswith(".md"):
        parts = rel_dir.split("/") if rel_dir else []
        for i in range(len(parts) - 1):
            if parts[i] == ".claude" and parts[i + 1] == "rules":
                return True
        if parts[-2:] == [".claude", "rules"]:
            return True
    return False


def load_excludes(path):
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except OSError as e:
        raise Err("cannot read settings %s: %s" % (path, e.strerror or e))
    except ValueError as e:
        raise Err("settings %s is not JSON: %s" % (path, e))
    if not isinstance(data, dict):
        raise Err("settings %s: top level is not an object" % path)
    ex = data.get("claudeMdExcludes", [])
    if not isinstance(ex, list) or not all(isinstance(x, str) for x in ex):
        raise Err("claudeMdExcludes in %s is not a list of strings" % path)
    return [glob_to_regex(g) for g in ex]


def tracked(root):
    try:
        p = subprocess.run(["git", "-C", root, "ls-files", "-z"],
                           capture_output=True, check=False)
    except OSError as e:
        raise Err("cannot run git: %s" % e)
    if p.returncode != 0:
        raise Err("%s is not a git repository" % root)
    return set(p.stdout.decode("utf-8", "surrogateescape").split("\0")) - {""}


def main(argv):
    ap = argparse.ArgumentParser(
        description="Find Claude Code instruction files that are not tracked here "
                    "and not excluded from loading.",
        epilog="Exit 0 none uncovered; 1 found uncovered files; 2 error, "
               'including "could not check" (a directory that cannot be read).')
    ap.add_argument("--root")
    ap.add_argument("--settings")
    try:
        args = ap.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    try:
        root = args.root
        if root is None:
            here = os.path.dirname(os.path.abspath(__file__))
            p = subprocess.run(["git", "-C", here, "rev-parse", "--show-toplevel"],
                               capture_output=True, text=True, check=False)
            if p.returncode != 0:
                raise Err("script directory is not in a git repository")
            root = p.stdout.strip()
        root = os.path.abspath(root)
        settings = args.settings or os.path.join(root, ".claude", "settings.json")
        ours_set = tracked(root)
        excludes = load_excludes(settings)
    except Err as e:
        print("error: %s" % e, file=sys.stderr)
        return 2

    skip_root = {"CLAUDE.md", "CLAUDE.local.md", ".claude/CLAUDE.md"}
    skip_dirs = {os.path.join(root, ".claude", "worktrees")}
    found = []
    unread = []  # os.walk drops a directory it cannot list unless told
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False,
                                                onerror=unread.append):
        dirnames[:] = [d for d in dirnames
                       if d != ".git" and os.path.join(dirpath, d) not in skip_dirs]
        rel_dir = os.path.relpath(dirpath, root)
        rel_dir = "" if rel_dir == "." else rel_dir.replace(os.sep, "/")
        for name in filenames:
            if not is_instruction(rel_dir, name):
                continue
            rel = (rel_dir + "/" + name) if rel_dir else name
            if rel in skip_root or rel.startswith(".claude/rules/"):
                continue
            found.append(rel)
    found.sort()

    n_ours = n_exc = 0
    uncovered = []
    for rel in found:
        if rel in ours_set:
            n_ours += 1
        elif any(rx.match(os.path.join(root, rel)) for rx in excludes):
            n_exc += 1
        else:
            uncovered.append(rel)
    for rel in uncovered:
        print("uncovered %s" % rel)
    print("summary found=%d ours=%d excluded=%d uncovered=%d"
          % (len(found), n_ours, n_exc, len(uncovered)))
    for e in sorted(unread, key=lambda e: e.filename):
        print("error: could not check %s: %s"
              % (os.path.relpath(e.filename, root), e.strerror or e), file=sys.stderr)
    if unread:
        return 2
    return 1 if uncovered else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
