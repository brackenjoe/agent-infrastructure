#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Joe Fernandez
#
# Security-audit subagents are told in prose what they may run: read the
# target, write only their scratch/, run target code only through
# tools/security-audit-sandbox.sh. Some ran Python on the host anyway. This
# one module is both halves of the fix:
#
#   hook mode  (no arguments, hook JSON on stdin): a PreToolUse hook, wired
#              with matcher "Bash|Read", that refuses an auditor's call
#              outside the policy below, before it runs;
#   scan mode  (--scan OUT [--projects DIR]): reads the subagent transcripts
#              of a finished run and prints every call that was outside the
#              policy and was not refused, so the parent can see what ran. It
#              judges by the same rules, plus two the hook cannot apply: it
#              knows the run and the agent (see Scan mode).
#
# Threat model: it catches a model's mistakes, not a hostile one. The shell
# parser below is deliberately small: a command it cannot parse is refused
# ("could not parse; simplify the command"), and nothing here stops an agent
# that is trying to get round it (a file written to scratch/ and run through
# an allowed tool that executes it is outside what this can see). The
# sandbox, not this hook, is the containment for target code.
#
# Hook mode
# ---------
# Acts only when agent_type == "auditor" AND agent_id is a non-empty string.
# Any other caller (the main session, every other agent type, an auditor
# call from the main thread): exit 0, no output, and json and re are not even
# imported when the input is a JSON-looking object that never says "auditor"
# (it is then not parsed at all); this runs on every Bash and Read call of
# every session.
# Otherwise classify(tool_name, tool_input, cwd) -> (ok, reason); not ok is a
# deny decision on stdout in the shape agent-spawn-guard.py prints, exit 0,
# the reason prefixed "audit-agent-guard:" and naming the fix. A classifier
# exception for an auditor is a deny with the exception, never a pass.
# Input that cannot be read or parsed (invalid UTF-8, a closed stdin, not a
# JSON object) and any other failure outside the classifier: the reason on
# stderr, exit 2, which blocks the call; never a traceback with exit 1. The
# bytes are decoded before anything else, so invalid UTF-8 is exit 2 for every
# caller, an auditor or not. Tools other than Bash and Read pass (the matcher
# keeps them away).
#
# The hook cannot tell which run or which agent a call belongs to: the
# agent_id it receives is Claude Code's, not the brief's name. So in hook mode
# a path under ANY run's directory is judged by the rules below as that
# run's path, and any agent's scratch/ is writable. A call that reads another
# run's target, or writes another agent's scratch/, passes the hook; scan mode
# reports it afterwards.
#
# Wire it in .claude/settings.json as a PreToolUse hook, matcher "Bash|Read",
# type command, onFailure "block", command
#   python3 -I "$CLAUDE_PROJECT_DIR/tools/claude-hooks/audit-agent-guard.py"
# Test: tools/test-audit-agent-guard.sh
# Log: AUDIT_AGENT_GUARD_LOG, if set, gets one line per auditor call
# (`pass` or `deny: reason`, then the tool). Best effort, never blocks.
#
# Policy
# ------
# RUNROOT = ~/.cache/security-audit/<run-id>/. The run a path belongs to is
# read from the path itself; <run>/out/run-metadata.json gives target,
# excluded_paths (relative to the target) and sandbox_available.
#   Readable: the target minus excluded_paths; <run>/out/; Claude Code's own
#   overflow files ~/.claude/projects/*/*/tool-results/**; /dev/null;
#   ~/.claude/skills/security-audit/** and this checkout's
#   tools/security-audit-skill/**. If the metadata cannot be read, anything
#   under the run directory except worktree/.git. Nothing else.
#   Excluded entries as security-audit-run.sh writes them: "fixtures/",
#   "__pycache__/", "missions/" (the std list, a bare name with a trailing
#   slash: matches a path component of that name at any depth), "static/
#   vendor/" (tracked vendor dirs, relative to the part) and any --exclude
#   PATH (a name or a relative path). A bare name matches at any depth; an
#   entry with a slash is a prefix taken from the target or, since targets
#   differ (target/<part>/<tree>), from any directory one level below it.
#   Read tool: file_path (realpath) must be readable.
#   Bash: parsed with the tokenizer and parser below (quotes, heredocs whose
#   body is data, pipes, && || ; & newline, subshells, $( ), backticks and
#   process substitution classified recursively, for/while/until/if/case,
#   [[ ]], (( )) arithmetic commands, { }, leading VAR=value, redirections,
#   comments, and simple functions: the body is checked where it is defined
#   and a call passes). `for ((` and `function f {` are refused as
#   unparseable. Also understood, so their paths are checked:
#     for loops: the body is walked once per word of the list, with the
#       variable set to it, so a literal word that is a path is checked as
#       the argument it becomes (read, or written by sed -i, rm, > and so on).
#       A word that cannot be resolved (a substitution, an unknown variable)
#       is an iteration with the variable unknown. More than 32 words, a list
#       that expands to nothing, or a loop over the positional parameters (no
#       `in`): the body is walked once with the variable unknown. At most 256
#       iterations are walked per Bash command, in all.
#     brace lists: an unquoted {a,b} in the words of a command or a for list
#       is expanded (nested and repeated lists too; at most 64 results, more
#       is unknown). A quoted brace, and a sequence {1..3}, is left as written.
#     arrays: NAME=(words), NAME+=(words) and the uses ${NAME[@]}, ${NAME[*]},
#       ${NAME[N]} when every element is known. An array that is not simple
#       (an operator among the elements) is a parse failure; one whose
#       elements cannot be resolved is unknown. A (( )) command makes every
#       variable it names unknown; $(( )) is an unknown value.
#   Allowed commands are the list ALLOWED; xargs, command, timeout N, time
#   and env run a command that must itself be allowed; env -C DIR and
#   --chdir DIR run it in DIR as a cd would. Refused forms of allowed ones:
#   sed w and e commands and s///w, s///e; sed -i unless every file is under
#   scratch/; find -delete and -fprint*; find -exec of a command not allowed
#   (a writer over files found outside scratch/ too); awk system(), a pipe,
#   -i / --include / -l / --load (gawk -i inplace edits files), and print >
#   to anything but "/dev/stderr" or "/dev/stdout" (a literal FILE in awk
#   getline < "FILE" must be readable; a computed one is not seen); sort -o outside scratch; sort --compress-program;
#   rg --pre; env -S; chmod --reference; ln; xargs running mkdir cp mv rm
#   touch tee chmod or sed -i (its targets arrive on stdin and cannot be
#   checked: loop over them, or use find -exec). mkdir cp mv rm touch tee
#   chmod and every output redirect write only under
#   <run>/out/agents/<id>/scratch/ (2>&1, >/dev/null, 2>/dev/null,
#   /dev/stdout, /dev/stderr and /dev/tty always); cp's sources must be
#   readable. ls, tree, du and find with no path, and grep -r or rg started
#   with no path and no stdin, read the working directory, which must be
#   readable.
#   tools/security-audit-sandbox.sh run|defaults|selfcheck is allowed unless
#   the metadata says sandbox_available is false (its --target readable, its
#   --scratch under a scratch/; what follows its first `--` is not
#   classified, but a command substitution or redirect anywhere in the
#   command still is); so is tools/security-audit-promote.py (alone or as
#   `python3 -I tools/security-audit-promote.py`). Each must be this
#   checkout's: the file the path resolves to is the hook's own sibling (../
#   from claude-hooks) or byte-identical to it; anything else is refused with
#   the sibling's path named. (The target of a `tools` audit holds its own
#   copy: a byte-identical one is the same code, a changed one is the code
#   under audit.) Not checked: a path that holds a variable that cannot be
#   resolved, or a relative one with no known working directory (a command
#   NAME with such a variable is refused outright). Everything else (python,
#   node, git, curl, make, bash, sh, a scratch script, ...) is refused.
#   dangerouslyDisableSandbox is refused. Any path argument (absolute, ~ or
#   $HOME, relative with .. or a bare relative one once the hook's cwd is
#   known) is checked after cd and literal VAR= tracking; a variable that
#   cannot be resolved passes; an unquoted variable is split into words as
#   the shell does. Pattern and script arguments of grep, rg, sed, awk and
#   jq, and echo/printf arguments, are not paths.
#   Beyond the brief's list also readable: Claude Code's background-task
#   output /tmp/claude-<uid>/*/*/tasks/* .
#   Known gaps: a recursive find, grep -r, rg, ls -R, diff -r or cp -r
#   started above an excluded directory still reads it; a script written to scratch/ and run by an
#   allowed tool that executes it is not seen; a variable set by an earlier
#   Bash call is unknown; a function's body is checked where it is defined,
#   so a path passed to a call of it is not; a variable set differently in
#   two branches keeps the last value written; jq's bundled -rf FILE (an
#   option cluster ending in f) is not read as a filter file; a sed script
#   with more than one r file checks only the last; paths that arrive on stdin
#   (xargs, while read) are not seen, only the xargs writers are refused;
#   a loop, array or brace word that cannot be resolved passes; a trusted
#   tool path with an unresolved variable passes; in hook mode another run's
#   files and another agent's scratch/ are not told apart (above).
#
# Scan mode
# ---------
#   audit-agent-guard.py --scan OUT [--projects DIR]    (default ~/.claude/projects)
# Transcripts are DIR/**/subagents/**/*.jsonl. One belongs to the run when the
# user messages before its first assistant message (all of them, not only the
# first) name OUT/briefs/<name>.md, after quotes are dropped and //, /./ and
# x/../ are collapsed; OUT may be spelt absolute, ~/..., $HOME/... or
# ${HOME}/... . Every tool call is judged. A call is any block whose type ends
# in "tool_use", in an assistant record (type "assistant" or a message with
# role assistant): Bash and Read by classify, SubagentHandback passes, the
# server tool "advisor" (it consults another model and touches nothing on the
# machine) passes, anything else, any other server tool (web_search,
# web_fetch, ...) included, is off-brief. Unlike the hook, scan mode knows the run
# (taken from OUT when OUT is under ~/.cache/security-audit) and the agent
# (the brief's name <name>): a path under another run's directory is not
# readable, and writes under scratch/ go only to <run>/out/agents/<name>/
# scratch/. Other agents' files inside the same OUT stay readable. A sandbox or
# promote path outside ~/.cache/security-audit that ends in tools/<name> is
# accepted without being compared to the checkout's file: the tool may have
# moved or changed since the run.
# A Remote Control session keeps every subagent transcript twice (.../subagents/agent-X.jsonl and
# .../remote-control/<sess>/subagents/agent-X.jsonl), the bytes slightly different. Every file is
# still read and judged in full, but an agent is the pair (brief, file name) and a call is keyed by
# (agent, block type, id, name, input, nth identical in its file): the same key in another copy is
# the same call, counted once and printed once, off-brief if any copy shows it off-brief and not
# refused. A transcript failure stays per file; a copy under remote-control/ says so in its reason.
# A call counts as refused (it did not run) only when its result is an error
# whose text STARTS, after whitespace and an optional <tool_use_error> tag,
# with a known refusal form: "PreToolUse:<Tool> hook error" or "... hook
# returned blocking error" (this hook's own, as Claude Code reports it:
# "PreToolUse:Bash hook error: audit-agent-guard: <reason>"), "Permission for
# this action|command was denied", "Permission to use <Tool ...> has been
# denied" (a command may stand between), "This agent|session is isolated in
# the worktree <dir> but this command ... Refusing to run it" (the worktree
# isolation's refusal), "The user doesn't want to proceed", "[Error: ]No such
# tool available", "Blocked: ". A timeout message, command output, or an Exit
# code result that merely contains such words is an executed call. One line
# per off-brief call (transcript, brief, tool, reason, the command's first 160
# characters).
# Failures, one line each, "FAILED | transcript | brief | reason", counted in
# the summary (a matched transcript is one whose brief was recognised):
#   - no tool call; a line that is not a JSON object (a truncated last line
#     included); a record whose message is not an object or whose content is
#     neither text nor a list;
#   - a block in an assistant record whose type is not tool_use-like and not
#     text, thinking, redacted_thinking or *tool_result; a tool_use-like block
#     in a user record; a tool_result whose call is not in the transcript (a
#     missing call line);
#   - an unmatched transcript, when it is under a subagents/ directory and was
#     modified since the run started (started_epoch in OUT/run-metadata.json,
#     written once by security-audit-run.sh setup; not that file's own
#     modification time, which later edits move; without the field every
#     transcript counts), whose opening names this run's id (as a whole word:
#     another run's id that ends in it is not this one), or
#     briefs/<name>.md for a brief that exists in this OUT spelt without a
#     leading / ~ or $ (a path that names another OUT is not this run's), or
#     that has a line that is not JSON before its first user message, or
#     cannot be read; an unlistable subagents/ directory likewise. A
#     transcript of another run that names its own run's brief path is skipped.
# Coverage: every OUT/agents/*/result.json, OUT/recon/recon-*.md and
# OUT/critic*.json needs a transcript with that brief name; a missing one is
# named ("missing coverage"). A brief in OUT/briefs/ that no transcript matched
# and that has no such result is printed as a "note" and does not fail (a brief
# may be built and never launched; a transcript the scan could not match is a
# failure above); security-audit-run.sh check prints the notes. No transcript at
# all is a failure. Exit 0 clean, 1 on off-brief calls, failures, missing
# coverage or no transcript, 2 on usage or when the scan itself raised an
# exception (one line on stderr).
import os
import sys

# json and re are imported lazily: the hook's first act is to ignore everyone
# who is not an auditor, and that must cost little more than starting python.
json = None
re = None
UNRES = "\ufdd0"
BR_O, BR_S, BR_C = "\ufdd1", "\ufdd2", "\ufdd3"     # an unquoted { , } in a word, until brace expansion
ALLOWED = frozenset("""
ls find grep egrep fgrep rg cat head tail sed awk gawk mawk nawk wc diff cmp cd pwd echo printf
sort uniq cut tr nl file stat tree du test [ [[ true false : basename dirname realpath
readlink xargs jq sha256sum sha1sum md5sum od xxd hexdump strings column comm paste tac rev seq read
export set local shift break continue exit return unset declare readonly typeset date sleep
command type which wait let time timeout env
mkdir cp mv rm touch tee chmod
""".split())
WRITERS = frozenset("mkdir cp mv rm touch tee chmod".split())
INTERP = frozenset("""
python python2 python3 pypy pypy3 node nodejs deno bun make gmake pytest tox nox uvicorn gunicorn flask
perl ruby php lua java javac go cargo rustc gcc cc g++ clang cmake ninja tclsh Rscript
bash sh zsh dash ksh fish eval source . exec nohup setsid script expect busybox sudo su doas
""".split())
NETGIT = frozenset("""
curl wget ssh scp sftp rsync nc ncat netcat socat telnet ftp tftp git gh pip pip3 pipx npm npx pnpm yarn
apt apt-get dpkg snap docker podman kubectl nmap dig host nslookup ping tailscale
""".split())
INTERP_MSG = ("use jq to read JSON, or run target code only through "
              "tools/security-audit-sandbox.sh run ... -- CMD (the command in your brief)")
NET_MSG = "this run has no network and no git history; read the files under the target instead"
PARSE_MSG = "could not parse; simplify the command (plain commands, pipes, quotes, heredocs and simple functions only)"
SANDBOX_NAME = "tools/security-audit-sandbox.sh"
PROMOTE_NAME = "tools/security-audit-promote.py"
PREFIX = "audit-agent-guard: "


class Deny(Exception):
    def __init__(self, code, msg):
        Exception.__init__(self, msg)
        self.code = code
        self.msg = msg


def _lazy():
    global re, json
    if re is None:
        import re as _re
        import json as _json
        re = _re
        json = _json


def home():
    return os.path.expanduser("~")


def cache_root():
    return os.path.join(home(), ".cache", "security-audit")


# ---------------------------------------------------------------- lexer

class Word:
    __slots__ = ("segs", "quoted", "apre", "arr")

    def __init__(self):
        self.arr = None     # the element Words of NAME=( ... )
        self.segs = []      # ('lit', s) ('var', name, default|None, quoted) ('sub', src) ('unres', raw)
        self.quoted = False
        self.apre = None    # "NAME=" or "NAME+=" prefix, split off for a possible assignment

    def add_lit(self, t):
        if self.segs and self.segs[-1][0] == "lit":
            self.segs[-1] = ("lit", self.segs[-1][1] + t)
        else:
            self.segs.append(("lit", t))

    def plain(self):
        if not self.quoted and all(g[0] == "lit" for g in self.segs):
            return unbrace("".join(g[1] for g in self.segs))
        return None

    def subs(self):
        out = [g[1] for g in self.segs if g[0] == "sub"]
        for e in self.arr or ():
            out.extend(e.subs())
        return out

    def unassign(self):
        if self.apre:
            self.segs.insert(0, ("lit", self.apre))
            self.apre = None
            if self.arr is not None:
                self.segs.append(("unres", "array"))

    def value(self, g, vars_):
        if g[1] in vars_:
            return vars_[g[1]]
        if g[1] == "HOME":
            return home()
        if g[2] is not None:
            return g[2]
        return UNRES

    def _arr(self, g, vars_):
        """The elements of an array reference, or None when they are not known."""
        a = vars_.get(g[1] + "[]")
        if not isinstance(a, list):
            return None
        if g[2].isdigit():
            i = int(g[2])
            return [a[i] if i < len(a) else ""]
        return a

    def _raw(self, vars_):
        out = []
        for g in self.segs:
            k = g[0]
            if k == "lit":
                out.append(g[1])
            elif k == "var":
                out.append(self.value(g, vars_))
            elif k == "arr":
                el = self._arr(g, vars_)
                out.append(UNRES if el is None else " ".join(el))
            else:
                out.append(UNRES)
        return "".join(out)

    def resolve(self, vars_):
        a = Arg(unbrace(self._raw(vars_)))
        a.s = any(g[0] == "sub" for g in self.segs)
        return a

    def fields(self, vars_):
        """What the shell makes of the word as a command argument: an unquoted variable is split on
        whitespace, an array reference gives one field per element, an unquoted {a,b} expands."""
        sub = any(g[0] == "sub" for g in self.segs)
        if not any((g[0] == "var" and not g[3]) or g[0] == "arr" for g in self.segs):
            texts = expand_braces(self._raw(vars_))
        else:
            fields, cur = [], []
            for g in self.segs:
                if g[0] == "var" and not g[3]:
                    v = self.value(g, vars_)
                    parts = v.split() if UNRES not in v else [v]
                    if not parts:
                        continue
                    if v[:1].isspace() and cur:
                        fields.append("".join(cur))
                        cur = []
                    cur.append(parts[0])
                    for p_ in parts[1:]:
                        fields.append("".join(cur))
                        cur = [p_]
                    if v[-1:].isspace() and len(parts) >= 1 and UNRES not in v:
                        fields.append("".join(cur))
                        cur = []
                elif g[0] == "arr":
                    el = self._arr(g, vars_)
                    if el is None:
                        cur.append(UNRES)
                    elif g[2] == "*" and g[3]:
                        cur.append(" ".join(el))
                    elif g[2].isdigit() or g[2] == "*":
                        cur.append(" ".join(el))
                    elif el:
                        cur.append(el[0])
                        for e_ in el[1:]:
                            fields.append("".join(cur))
                            cur = [e_]
                elif g[0] == "lit":
                    cur.append(g[1])
                elif g[0] == "var":
                    cur.append(self.value(g, vars_))
                else:
                    cur.append(UNRES)
            if cur or not fields:
                fields.append("".join(cur))
            texts = []
            for f in fields:
                texts.extend(expand_braces(f))
        out = []
        for f in texts:
            a = Arg(f)
            a.s = sub
            out.append(a)
        return out


def unbrace(t):
    return t.replace(BR_O, "{").replace(BR_S, ",").replace(BR_C, "}")


def expand_braces(t):
    """Expand simple comma lists, {a,b}{c,d}; the braces are the unquoted ones (sentinels). More than
    64 results, or no list at all, leaves the word as written (the unresolved marker for too many)."""
    if BR_O not in t:
        return [unbrace(t)]

    def exp(t, start):
        i = t.find(BR_O, start)
        while i >= 0:
            depth, commas, k = 0, [], i
            while k < len(t):
                c = t[k]
                if c == BR_O:
                    depth += 1
                elif c == BR_C:
                    depth -= 1
                    if depth == 0:
                        break
                elif c == BR_S and depth == 1:
                    commas.append(k)
                k += 1
            if k < len(t) and commas:
                pre, post, prev, res = t[:i], t[k + 1:], i + 1, []
                for c in commas + [k]:
                    res.extend(exp(pre + t[prev:c] + post, i))
                    if len(res) > 64:
                        return res
                    prev = c + 1
                return res
            i = t.find(BR_O, i + 1)
        return [t]
    r = exp(t, 0)
    if len(r) > 64:
        return [UNRES]
    return [unbrace(x) for x in r]


class Arg:
    __slots__ = ("t", "u", "s")

    def __init__(self, t):
        self.t = t
        self.u = UNRES in t
        self.s = False      # the word held a command substitution


class Lexer:
    def __init__(self, src):
        self.s = src
        self.n = len(src)
        self.i = 0
        self.toks = []
        self.pend = []

    # ---- scanners
    def find_close_paren(self, i):
        """i is just after '$(' or '<('; return the index of the matching ')'."""
        s, n, depth = self.s, self.n, 1
        while i < n:
            c = s[i]
            if c == "\\":
                i += 2
                continue
            if c == "'":
                j = s.find("'", i + 1)
                if j < 0:
                    raise Deny("parse", PARSE_MSG)
                i = j + 1
                continue
            if c == '"':
                i = self.skip_dq(i + 1)
                continue
            if c == "`":
                j = self.find_backtick(i + 1)
                i = j + 1
                continue
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
                if depth == 0:
                    return i
            i += 1
        raise Deny("parse", PARSE_MSG)

    def skip_dq(self, i):
        s, n = self.s, self.n
        while i < n:
            c = s[i]
            if c == "\\":
                i += 2
                continue
            if c == '"':
                return i + 1
            if c == "$" and s.startswith("(", i + 1):
                i = self.find_close_paren(i + 2) + 1
                continue
            if c == "`":
                i = self.find_backtick(i + 1) + 1
                continue
            i += 1
        raise Deny("parse", PARSE_MSG)

    def find_backtick(self, i):
        s, n = self.s, self.n
        while i < n:
            if s[i] == "\\":
                i += 2
                continue
            if s[i] == "`":
                return i
            i += 1
        raise Deny("parse", PARSE_MSG)

    def find_close_brace(self, i):
        s, n, depth = self.s, self.n, 1
        while i < n:
            c = s[i]
            if c == "\\":
                i += 2
                continue
            if c == "'":
                j = s.find("'", i + 1)
                if j < 0:
                    raise Deny("parse", PARSE_MSG)
                i = j + 1
                continue
            if c == '"':
                i = self.skip_dq(i + 1)
                continue
            if c == "{":
                depth += 1
            elif c == "}":
                depth -= 1
                if depth == 0:
                    return i
            i += 1
        raise Deny("parse", PARSE_MSG)

    def backtick_body(self, a, b):
        raw = self.s[a:b]
        out, i = [], 0
        while i < len(raw):
            if raw[i] == "\\" and i + 1 < len(raw) and raw[i + 1] in "`\\$":
                out.append(raw[i + 1])
                i += 2
            else:
                out.append(raw[i])
                i += 1
        return "".join(out)

    def param(self, expr, q):
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)$", expr)
        if m:
            return ("var", m.group(1), None, q)
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*):?-([^$`'\"\\{}]*)$", expr)
        if m:
            return ("var", m.group(1), m.group(2), q)
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)\[(@|\*|[0-9]+)\]$", expr)
        if m:
            return ("arr", m.group(1), m.group(2), q)
        return ("unres", expr)

    def dollar(self, w, i, in_dq):
        s = self.s
        nx = s[i + 1:i + 2]
        if nx == "(":
            j = self.find_close_paren(i + 2)
            if s.startswith("(", i + 2) and s.startswith(")", j - 1):
                w.segs.append(("unres", "arith"))
            else:
                w.segs.append(("sub", s[i + 2:j]))
            return j + 1
        if nx == "{":
            j = self.find_close_brace(i + 2)
            w.segs.append(self.param(s[i + 2:j], in_dq))
            return j + 1
        if nx == "'" and not in_dq:
            j, buf = i + 2, []
            while j < self.n and s[j] != "'":
                if s[j] == "\\" and j + 1 < self.n:
                    buf.append(s[j + 1])
                    j += 2
                else:
                    buf.append(s[j])
                    j += 1
            if j >= self.n:
                raise Deny("parse", PARSE_MSG)
            w.add_lit("".join(buf))
            w.quoted = True
            return j + 1
        if nx == '"' and not in_dq:
            w.quoted = True
            return self.scan_dq(w, i + 2, False)
        m = re.compile(r"[A-Za-z_][A-Za-z0-9_]*").match(s, i + 1)
        if m:
            w.segs.append(("var", m.group(), None, in_dq))
            return m.end()
        if nx and nx in "?$#!-@*0123456789":
            w.segs.append(("unres", "$" + nx))
            return i + 2
        w.add_lit("$")
        return i + 1

    def scan_dq(self, w, i, heredoc):
        s, n, buf = self.s, self.n, []

        def flush():
            if buf:
                w.add_lit("".join(buf))
                del buf[:]
        while i < n:
            c = s[i]
            if c == '"' and not heredoc:
                flush()
                return i + 1
            if c == "\\" and i + 1 < n:
                nxt = s[i + 1]
                if nxt in '$`"\\':
                    buf.append(nxt)
                    i += 2
                elif nxt == "\n":
                    i += 2
                else:
                    buf.append("\\")
                    i += 1
                continue
            if c == "$":
                flush()
                i = self.dollar(w, i, True)
                continue
            if c == "`":
                flush()
                j = self.find_backtick(i + 1)
                w.segs.append(("sub", self.backtick_body(i + 1, j)))
                i = j + 1
                continue
            buf.append(c)
            i += 1
        if not heredoc:
            raise Deny("parse", PARSE_MSG)
        flush()
        return i

    # ---- words
    def word_obj(self):
        s, n = self.s, self.n
        i = self.i
        w = Word()
        m = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\+?=").match(s, i)
        if m:
            w.apre = m.group()
            i = m.end()
            if s[i:i + 1] == "(":
                return self.array_literal(w, i + 1)
        elif s[i:i + 1] == "~" and (s[i + 1:i + 2] in ("", "/", " ", "\t", "\n", ";", "&", "|", ")")):
            w.segs.append(("var", "HOME", None, True))
            i += 1
        while i < n:
            c = s[i]
            if c in " \t\n;&|()<>":
                break
            if c == "\\":
                if i + 1 < n:
                    if s[i + 1] == "\n":
                        i += 2
                        continue
                    w.add_lit(s[i + 1])
                    w.quoted = True
                    i += 2
                else:
                    i += 1
                continue
            if c == "'":
                j = s.find("'", i + 1)
                if j < 0:
                    raise Deny("parse", PARSE_MSG)
                w.add_lit(s[i + 1:j])
                w.quoted = True
                i = j + 1
                continue
            if c == '"':
                w.quoted = True
                i = self.scan_dq(w, i + 1, False)
                continue
            if c == "$":
                i = self.dollar(w, i, False)
                continue
            if c == "`":
                j = self.find_backtick(i + 1)
                w.segs.append(("sub", self.backtick_body(i + 1, j)))
                i = j + 1
                continue
            w.add_lit({"{": BR_O, ",": BR_S, "}": BR_C}.get(c, c))
            i += 1
        if i == self.i:
            raise Deny("parse", PARSE_MSG)
        self.i = i
        return w

    def array_literal(self, w, i):
        """NAME=( word ... ): the elements are words; operators and redirects are not allowed."""
        s, n = self.s, self.n
        els = []
        while True:
            while i < n and s[i] in " \t\n":
                i += 1
            if i >= n or s[i] in ";&|<>(#":
                raise Deny("parse", PARSE_MSG)
            if s[i] == ")":
                i += 1
                break
            self.i = i
            e = self.word_obj()
            e.unassign()
            els.append(e)
            i = self.i
        self.i = i
        w.arr = els
        return w

    def skip_blanks(self):
        while self.i < self.n and self.s[self.i] in " \t":
            self.i += 1

    def redirect(self, fd):
        s = self.s
        i = self.i
        for op in ("<<<", "<<-", "<<", "<>", "<&", ">&", ">>", ">|", "<", ">"):
            if s.startswith(op, i):
                break
        self.i = i + len(op)
        self.skip_blanks()
        if self.i >= self.n or s[self.i] in "\n;&|()<>":
            raise Deny("parse", PARSE_MSG)
        target = self.word_obj()
        holder = None
        if op in ("<<", "<<-"):
            delim = unbrace("".join(g[1] for g in target.segs if g[0] == "lit"))
            holder = {"body": "", "segs": []}
            self.pend.append((holder, delim, op == "<<-", target.quoted))
        self.toks.append(("redir", op, fd, target, holder))

    def read_heredocs(self):
        s = self.s
        for holder, delim, strip, quoted in self.pend:
            lines = []
            while self.i < self.n:
                j = s.find("\n", self.i)
                line = s[self.i:j] if j >= 0 else s[self.i:]
                self.i = j + 1 if j >= 0 else self.n
                if (line.lstrip("\t") if strip else line) == delim:
                    break
                lines.append(line)
            body = "\n".join(lines)
            holder["body"] = body
            if not quoted and ("$" in body or "`" in body):
                w = Word()
                Lexer(body).scan_dq(w, 0, True)
                holder["segs"] = w.segs
        self.pend = []

    ARITH_PREV = ("\n", ";", "&", "&&", "||", "|", "|&", "(", ")", ";;", ";&", ";;&")
    ARITH_KW = ("then", "do", "else", "elif", "if", "while", "until", "!", "time", "{")

    def arith_here(self):
        """At `((`: an arithmetic command ((expr)) when a command could start here and the
        parentheses close together; anything else stays a (nested) subshell or a parse error."""
        prev = self.toks[-1] if self.toks else None
        if not (prev is None or (prev[0] == "op" and prev[1] in self.ARITH_PREV)
                or (prev[0] == "w" and prev[1].plain() in self.ARITH_KW)):
            return False
        try:
            j = self.find_close_paren(self.i + 1)
        except Deny:
            return False
        if self.s[j - 1:j] != ")" or j - 1 <= self.i + 1:
            return False
        depth = 0
        for c in self.s[self.i + 2:j - 1]:
            depth += (c == "(") - (c == ")")
            if depth < 0:
                return False
        return depth == 0

    def lex(self):
        s, n = self.s, self.n
        fd_re = re.compile(r"[0-9]+(?=[<>])")
        while self.i < n:
            c = s[self.i]
            if c in " \t":
                self.i += 1
            elif c == "\\" and s.startswith("\n", self.i + 1):
                self.i += 2
            elif c == "#":
                j = s.find("\n", self.i)
                self.i = n if j < 0 else j
            elif c == "\n":
                self.toks.append(("op", "\n"))
                self.i += 1
                self.read_heredocs()
            elif c == "&" and s.startswith("&>", self.i):
                op = "&>>" if s.startswith("&>>", self.i) else "&>"
                self.i += len(op)
                self.skip_blanks()
                if self.i >= n or s[self.i] in "\n;&|()<>":
                    raise Deny("parse", PARSE_MSG)
                self.toks.append(("redir", op, None, self.word_obj(), None))
            elif c == "(" and s.startswith("((", self.i) and self.arith_here():
                j = self.find_close_paren(self.i + 1)
                self.toks.append(("arith", s[self.i + 2:j - 1]))
                self.i = j + 1
            elif c in ";&|()":
                for op in (";;&", "&&", "||", ";;", "|&", ";&"):
                    if s.startswith(op, self.i):
                        break
                else:
                    op = c
                self.toks.append(("op", op))
                self.i += len(op)
            elif c in "<>" and s.startswith("(", self.i + 1):
                j = self.find_close_paren(self.i + 2)
                w = Word()
                w.segs.append(("sub", s[self.i + 2:j]))
                self.toks.append(("w", w))
                self.i = j + 1
            elif c in "<>":
                self.redirect(None)
            else:
                m = fd_re.match(s, self.i)
                if m:
                    self.i = m.end()
                    self.redirect(m.group())
                else:
                    self.toks.append(("w", self.word_obj()))
        if self.pend:
            self.read_heredocs()
        return self.toks


# ---------------------------------------------------------------- parser
# Nodes: ('list', [andor]) ('andor', [pipe]) ('pipe', [cmd]) ('simple', assigns,
# words, redirs) ('group', [list]) ('for', var, words, list) ('case', word,
# [list]) ('subshell', list) ('dbl', words) ('redirected', node, redirs).

class Parser:
    def __init__(self, toks):
        self.t = toks
        self.p = 0

    def peek(self):
        return self.t[self.p] if self.p < len(self.t) else None

    def kw(self):
        t = self.peek()
        if t and t[0] == "w":
            return t[1].plain()
        return None

    def is_op(self, *ops):
        t = self.peek()
        return bool(t and t[0] == "op" and t[1] in ops)

    def skip_nl(self):
        while self.is_op("\n"):
            self.p += 1

    def expect_kw(self, name):
        if self.kw() != name:
            raise Deny("parse", PARSE_MSG)
        self.p += 1

    def expect_op(self, op):
        if not self.is_op(op):
            raise Deny("parse", PARSE_MSG)
        self.p += 1

    def stop_here(self, stops):
        t = self.peek()
        if t is None:
            return True
        if t[0] == "op":
            return t[1] in stops
        if t[0] == "w":
            return t[1].plain() in stops
        return False

    def parse_list(self, stops):
        items = []
        while True:
            while self.is_op("\n", ";"):
                self.p += 1
            if self.peek() is None or self.stop_here(stops):
                break
            items.append(self.parse_andor())
            if self.peek() is None:
                break
            if self.is_op("\n", ";", "&"):
                self.p += 1
                continue
            if self.stop_here(stops):
                break
            raise Deny("parse", PARSE_MSG)
        return ("list", items)

    def parse_andor(self):
        items = [self.parse_pipeline()]
        while self.is_op("&&", "||"):
            self.p += 1
            self.skip_nl()
            items.append(self.parse_pipeline())
        return ("andor", items)

    def parse_pipeline(self):
        while self.kw() in ("!", "time"):
            self.p += 1
            while self.kw() in ("-p", "--"):
                self.p += 1
        cmds = [self.parse_command()]
        while self.is_op("|", "|&"):
            self.p += 1
            self.skip_nl()
            cmds.append(self.parse_command())
        return ("pipe", cmds)

    def trailing_redirs(self, node):
        redirs = []
        while self.peek() and self.peek()[0] == "redir":
            redirs.append(self.peek())
            self.p += 1
        return ("redirected", node, redirs) if redirs else node

    def parse_command(self):
        t = self.peek()
        if t is None:
            raise Deny("parse", PARSE_MSG)
        if t[0] == "arith":
            self.p += 1
            return self.trailing_redirs(("arith", t[1]))
        if t[0] == "op":
            if t[1] != "(":
                raise Deny("parse", PARSE_MSG)
            self.p += 1
            if self.is_op("("):
                raise Deny("parse", PARSE_MSG)
            body = self.parse_list({")"})
            self.expect_op(")")
            return self.trailing_redirs(("subshell", body))
        k = self.kw()
        t1 = self.t[self.p + 1] if self.p + 1 < len(self.t) else None
        t2 = self.t[self.p + 2] if self.p + 2 < len(self.t) else None
        if (k and t1 and t2 and t1[0] == "op" and t1[1] == "(" and t2[0] == "op" and t2[1] == ")"
                and re.match(r"^[A-Za-z_][A-Za-z0-9_.-]*$", k)):
            self.p += 3
            self.skip_nl()
            return ("funcdef", k, self.parse_command())
        if k in ("then", "elif", "else", "fi", "do", "done", "esac", "}", "in", "function"):
            raise Deny("parse", PARSE_MSG)
        if k == "if":
            self.p += 1
            parts = [self.parse_list({"then"})]
            self.expect_kw("then")
            parts.append(self.parse_list({"elif", "else", "fi"}))
            while self.kw() == "elif":
                self.p += 1
                parts.append(self.parse_list({"then"}))
                self.expect_kw("then")
                parts.append(self.parse_list({"elif", "else", "fi"}))
            if self.kw() == "else":
                self.p += 1
                parts.append(self.parse_list({"fi"}))
            self.expect_kw("fi")
            return self.trailing_redirs(("group", parts))
        if k in ("while", "until"):
            self.p += 1
            parts = [self.parse_list({"do"})]
            self.expect_kw("do")
            parts.append(self.parse_list({"done"}))
            self.expect_kw("done")
            return self.trailing_redirs(("group", parts))
        if k == "for":
            self.p += 1
            t2 = self.peek()
            if not (t2 and t2[0] == "w" and t2[1].plain()):
                raise Deny("parse", PARSE_MSG)
            var = t2[1].plain()
            self.p += 1
            words = []
            if self.kw() == "in":
                self.p += 1
                while self.peek() and self.peek()[0] == "w":
                    w = self.peek()[1]
                    w.unassign()
                    words.append(w)
                    self.p += 1
            while self.is_op("\n", ";"):
                self.p += 1
            self.expect_kw("do")
            body = self.parse_list({"done"})
            self.expect_kw("done")
            return self.trailing_redirs(("for", var, words, body))
        if k == "case":
            self.p += 1
            t2 = self.peek()
            if not (t2 and t2[0] == "w"):
                raise Deny("parse", PARSE_MSG)
            t2[1].unassign()
            subject = t2[1]
            self.p += 1
            self.skip_nl()
            self.expect_kw("in")
            lists = []
            while True:
                while self.is_op("\n", ";"):
                    self.p += 1
                if self.kw() == "esac":
                    self.p += 1
                    break
                if self.is_op("("):
                    self.p += 1
                while not self.is_op(")"):
                    t3 = self.peek()
                    if t3 is None or not (t3[0] == "w" or (t3[0] == "op" and t3[1] == "|")):
                        raise Deny("parse", PARSE_MSG)
                    self.p += 1
                self.p += 1
                lists.append(self.parse_list({";;", ";&", ";;&", "esac"}))
                if self.is_op(";;", ";&", ";;&"):
                    self.p += 1
            return self.trailing_redirs(("case", subject, lists))
        if k == "{":
            self.p += 1
            body = self.parse_list({"}"})
            self.expect_kw("}")
            return self.trailing_redirs(("group", [body]))
        if k == "[[":
            self.p += 1
            words = []
            while True:
                t3 = self.peek()
                if t3 is None:
                    raise Deny("parse", PARSE_MSG)
                self.p += 1
                if t3[0] == "w":
                    if t3[1].plain() == "]]":
                        break
                    t3[1].unassign()
                    words.append(t3[1])
                elif t3[0] == "redir":
                    t3[3].unassign()
                    words.append(t3[3])
            return self.trailing_redirs(("dbl", words))
        assigns, words, redirs = [], [], []
        while True:
            t = self.peek()
            if t is None:
                break
            if t[0] == "w":
                w = t[1]
                self.p += 1
                if not words and w.apre:
                    assigns.append(w)
                else:
                    w.unassign()
                    words.append(w)
            elif t[0] == "redir":
                redirs.append(t)
                self.p += 1
            else:
                break
        if not (assigns or words or redirs):
            raise Deny("parse", PARSE_MSG)
        if self.is_op("(") and words:
            raise Deny("parse", PARSE_MSG)
        return ("simple", assigns, words, redirs)


def parse(src):
    toks = Lexer(src).lex()
    p = Parser(toks)
    node = p.parse_list(set())
    if p.peek() is not None:
        raise Deny("parse", PARSE_MSG)
    return node


# ---------------------------------------------------------------- policy

_META = {}
# Scan mode only: {"run": run id or None, "agent": the brief's name, "tools_by_tail": True}. The hook cannot
# know which run or agent a call belongs to, so with no policy any run's files pass the path rules.
_policy = None


def load_meta(run):
    _lazy()
    if run in _META:
        return _META[run]
    meta = None
    try:
        with open(os.path.join(cache_root(), run, "out", "run-metadata.json")) as fh:
            d = json.load(fh)
        if isinstance(d, dict) and isinstance(d.get("target"), str) and d["target"]:
            ex = d.get("excluded_paths")
            meta = {
                "target": os.path.realpath(d["target"]),
                "excluded": [e for e in ex if isinstance(e, str)] if isinstance(ex, list) else [],
                "sandbox": d.get("sandbox_available") is not False,
            }
    except Exception:
        meta = None
    _META[run] = meta
    return meta


def split_run(p):
    """(run, comps below the run dir) for a path under RUNROOT, else (None, None)."""
    root = cache_root()
    if p == root or not p.startswith(root + "/"):
        return None, None
    comps = p[len(root) + 1:].split("/")
    return comps[0], comps[1:]


def excluded(comps, entries):
    from fnmatch import fnmatch
    for e in entries:
        e = e.strip()
        if e.startswith("./"):
            e = e[2:]
        e = e.strip("/")
        if not e:
            continue
        glob = any(c in e for c in "*?[")
        if "/" not in e:
            if e in comps or (glob and any(fnmatch(c, e) for c in comps)):
                return True
            continue
        ec = e.split("/")
        for off in (0, 1):
            seg = comps[off:off + len(ec)]
            if len(seg) == len(ec) and (seg == ec or (glob and all(fnmatch(a, b) for a, b in zip(seg, ec)))):
                return True
    return False


def skill_roots():
    here = os.path.dirname(os.path.realpath(__file__))
    roots = [os.path.join(home(), ".claude", "skills", "security-audit"),
             os.path.join(os.path.dirname(here), "security-audit-skill")]
    return [os.path.realpath(r) for r in roots]


def under(p, root):
    return p == root or p.startswith(root.rstrip("/") + "/")


def readable(p):
    if p in ("/dev/null", "/dev/stdin"):
        return True
    run, comps = split_run(p)
    if run is not None:
        if _policy and _policy.get("run") and run != _policy["run"]:
            return False
        meta = load_meta(run)
        if not comps:
            return meta is None
        if meta is None:
            return not (comps[0] == "worktree" and len(comps) > 1 and comps[1] == ".git") \
                and not (comps == ["worktree", ".git"])
        if comps[0] == "out":
            return True
        t = meta["target"]
        if under(p, t):
            rel = p[len(t):].strip("/")
            return not excluded(rel.split("/") if rel else [], meta["excluded"])
        return False
    for r in skill_roots():
        if under(p, r):
            return True
    m = re.match(r"^/tmp/claude-[0-9]+/[^/]+/[^/]+/tasks/[^/]+$", p)
    if m:
        return True        # Claude Code's own background-task output (a deviation, see the header)
    proj = os.path.join(home(), ".claude", "projects")
    if p.startswith(proj + "/"):
        c = p[len(proj) + 1:].split("/")
        if len(c) >= 4 and c[2] == "tool-results":
            return True
    return False


def scratch_ok(p):
    if p in ("/dev/null", "/dev/stdout", "/dev/stderr", "/dev/tty"):
        return True
    run, comps = split_run(p)
    return run is not None and len(comps) >= 4 and comps[0] == "out" and comps[1] == "agents" \
        and comps[3] == "scratch" \
        and not (_policy and ((_policy.get("run") and run != _policy["run"]) or comps[2] != _policy["agent"]))


def scope_note(p):
    """Scan mode: why a path under the cache is refused when it is another run's or agent's."""
    run, comps = split_run(p)
    if not _policy or run is None:
        return ""
    if _policy.get("run") and run != _policy["run"]:
        return " (it is in another run's directory, not this run's)"
    if comps[:2] == ["out", "agents"] and len(comps) >= 4 and comps[3] == "scratch" and comps[2] != _policy["agent"]:
        return " (it is another agent's scratch/, not %s's)" % _policy["agent"]
    return ""


class State:
    __slots__ = ("cwd", "vars")

    def __init__(self, cwd, vars_=None):
        self.cwd = cwd
        self.vars = dict(vars_ or {})

    def copy(self):
        return State(self.cwd, self.vars)


def resolve_path(text, st):
    """Absolute normalised path for a literal argument, or None when it cannot be known."""
    if UNRES in text:
        return None
    if text in ("/dev/null", "/dev/stdout", "/dev/stderr", "/dev/stdin", "/dev/tty"):
        return text
    if text.startswith("~"):
        return "/~"
    if text.startswith("/"):
        p = text
    else:
        if st.cwd is None:
            return None
        p = os.path.join(st.cwd, text)
    return os.path.realpath(p)


def glob_dir(text):
    """For an argument with glob characters: the directory part before the first one."""
    k = min([text.find(c) for c in "*?[" if c in text] or [-1])
    if k < 0:
        return text
    d = text[:k]
    j = d.rfind("/")
    return d[:j + 1] if j >= 0 else ""


def has_glob(text):
    return any(c in text for c in "*?[")


READ_HINT = ("read only the target (minus the excluded paths), your run's out/ and the skill; "
             "use absolute paths under the target")
WRITE_HINT = "write only under <run>/out/agents/<your id>/scratch/"


class Checker:
    def __init__(self, cwd):
        self.start_cwd = cwd if isinstance(cwd, str) and cwd.startswith("/") else None
        self.funcs = set()
        self.xargs = 0          # > 0 while checking the command an xargs runs
        self.loops = 256        # for-loop iterations still to be walked, in all

    # ---- path checks
    def check_read(self, a, st, what="path"):
        if a.u:
            return
        t = a.t
        if has_glob(t):
            t = glob_dir(t)
            if t == "":
                t = "."
        p = resolve_path(t, st)
        if p is None:
            return
        if not readable(p):
            raise Deny("path-read", "%s %s is outside what an audit may read%s: %s"
                       % (what, shorten(a.t), scope_note(p), READ_HINT))

    def check_write(self, a, st):
        if a.u:
            return
        t = a.t
        if has_glob(t):
            t = glob_dir(t) or "."
        p = resolve_path(t, st)
        if p is None:
            return
        if not scratch_ok(p):
            raise Deny("path-write", "writing %s is not allowed%s: %s" % (shorten(a.t), scope_note(p), WRITE_HINT))

    def check_cwd_read(self, st, what):
        if st.cwd is not None and not readable(os.path.realpath(st.cwd)):
            raise Deny("cwd", "%s with no path would read the working directory (%s), which is outside "
                              "what an audit may read: cd into the target first or give a path under it"
                       % (what, shorten(st.cwd)))

    # ---- walking
    def sub(self, src, st):
        try:
            node = parse(src)
        except Deny as e:
            raise Deny(e.code, "inside a command substitution: " + e.msg)
        self.walk(node, st.copy(), True)

    def word_subs(self, w, st):
        for src in w.subs():
            self.sub(src, st)

    def redir_checks(self, redirs, st):
        stdin = False
        for r in redirs:
            _, op, fd, target, holder = r
            self.word_subs(target, st)
            if holder:
                for g in holder["segs"]:
                    if g[0] == "sub":
                        self.sub(g[1], st)
            a = target.resolve(st.vars)
            if op in ("<", "<<", "<<-", "<<<", "<>", "<&"):
                stdin = True
            if op in ("<", "<>") and not a.u:
                self.check_read(a, st, "input redirect from")
            if op in (">", ">>", ">|", "&>", "&>>", "<>"):
                self.check_write(a, st)
            elif op == ">&" and not (a.t.isdigit() or a.t == "-"):
                self.check_write(a, st)
        return stdin

    def walk(self, node, st, fp):
        k = node[0]
        if k == "list":
            for it in node[1]:
                self.walk(it, st, fp)
        elif k == "andor":
            for it in node[1]:
                self.walk(it, st, fp)
        elif k == "pipe":
            cmds = node[1]
            if len(cmds) == 1:
                self.walk(cmds[0], st, fp)
            else:
                for n, c in enumerate(cmds):
                    self.walk(c, st.copy(), fp and n == 0)
        elif k == "simple":
            self.simple(node, st, fp)
        elif k == "group":
            for lst in node[1]:
                self.walk(lst, st, fp)
        elif k == "subshell":
            self.walk(node[1], st.copy(), fp)
        elif k == "for":
            self.for_loop(node, st)
        elif k == "case":
            self.word_subs(node[1], st)
            for lst in node[2]:
                self.walk(lst, st, fp)
        elif k == "dbl":
            for w in node[1]:
                self.word_subs(w, st)
        elif k == "arith":
            w = Word()
            Lexer(node[1]).scan_dq(w, 0, True)
            self.word_subs(w, st)
            for name in re.findall(r"[A-Za-z_][A-Za-z0-9_]*", node[1]):
                st.vars.pop(name, None)
                st.vars.pop(name + "[]", None)
        elif k == "funcdef":
            # the body is checked here, as written, with the variables known now
            self.funcs.add(node[1])
            self.walk(node[2], st.copy(), False)
        elif k == "redirected":
            self.redir_checks(node[2], st)
            self.walk(node[1], st, fp)
        else:
            raise Deny("parse", PARSE_MSG)

    def for_loop(self, node, st):
        """The body is walked once per literal word with the variable set to it, so a word that is a
        path is checked as the argument it becomes; a word that cannot be resolved (a substitution,
        an unknown variable), a loop over the positional parameters or more than 32 words walks it
        once with the variable unknown."""
        _, var, words, body = node
        for w in words:
            self.word_subs(w, st)
        vals = []
        for w in words:
            vals.extend(w.fields(st.vars))
        if words and 0 < len(vals) <= 32 and self.loops >= len(vals):
            self.loops -= len(vals)
            for a in vals:
                if a.u:
                    st.vars.pop(var, None)
                else:
                    st.vars[var] = a.t
                self.walk(body, st, False)
        else:
            st.vars.pop(var, None)
            self.walk(body, st, False)
        st.vars.pop(var, None)

    def simple(self, node, st, fp):
        _, assigns, words, redirs = node
        for w in assigns + words:
            self.word_subs(w, st)
        stdin = self.redir_checks(redirs, st)
        if not words:
            for w in assigns:
                name = w.apre.rstrip("=").rstrip("+")
                if w.arr is not None:
                    self.array_assign(w, name, st)
                    continue
                val = w.resolve(st.vars)
                if w.apre.endswith("+="):
                    if val.u or name not in st.vars:
                        st.vars.pop(name, None)
                    else:
                        st.vars[name] += val.t
                elif val.u:
                    st.vars.pop(name, None)
                else:
                    st.vars[name] = val.t
            return
        env = st
        if assigns:
            env = st.copy()
            for w in assigns:
                if w.arr is not None:
                    continue
                val = w.resolve(env.vars)
                name = w.apre.rstrip("=").rstrip("+")
                if val.u:
                    env.vars.pop(name, None)
                else:
                    env.vars[name] = val.t
        args = []
        for w in words:
            args.extend(w.fields(env.vars))
        if not args:
            return
        self.command(args[0], args[1:], env, fp and not stdin, stdin)
        if env is not st:
            st.cwd = env.cwd

    def array_assign(self, w, name, st):
        vals, known = [], True
        for e in w.arr:
            for a in e.fields(st.vars):
                known = known and not a.u
                vals.append(a.t)
        key = name + "[]"
        if w.apre.endswith("+="):
            if known and isinstance(st.vars.get(key), list):
                st.vars[key] = st.vars[key] + vals
            else:
                st.vars.pop(key, None)
        elif known:
            st.vars[key] = vals
        else:
            st.vars.pop(key, None)
        st.vars.pop(name, None)

    # ---- commands
    def command(self, name, args, st, fp, stdin=False):
        if name.u:
            raise Deny("notallowed", "the command name is computed at run time; write the command out")
        base = name.t
        if base in self.funcs:
            return
        if "/" in base:
            if base.endswith(SANDBOX_NAME):
                self.trusted_tool(name, st)
                return self.sandbox(args, st)
            if base.endswith(PROMOTE_NAME):
                self.trusted_tool(name, st)
                return
            d, b = os.path.split(base)
            if d in ("/usr/bin", "/bin", "/usr/local/bin") and b in ALLOWED:
                base = b
            elif re.match(r"^python[0-9.]*$", b) and args and self.promote_call(args, st):
                return
            else:
                self.refuse_name(b or base, path=True)
        if re.match(r"^python[0-9.]*$", base):
            if self.promote_call(args, st):
                return
        if base not in ALLOWED:
            self.refuse_name(base)
        if base in WRITERS:
            return self.c_writer(base, args, st)
        h = getattr(self, "c_" + base, None) if base.isidentifier() else None
        if h is not None:
            return h(args, st, fp)
        if base in READERS:
            return self.c_reader(base, args, st, fp)

    def promote_call(self, args, st=None):
        for a in args:
            if a.t.startswith("-"):
                continue
            if a.t.endswith(PROMOTE_NAME):
                if st is not None:
                    self.trusted_tool(a, st)
                return True
            return False
        return False

    def trusted_tool(self, a, st):
        """The sandbox and promote tools are the checkout's: the resolved file is this hook's own
        sibling (../ from claude-hooks) or byte-identical to it. A copy inside a run is never that
        by accident (the target of a `tools` audit holds its own, and that is the code under
        audit). A path with a variable in it, or a relative one with no known cwd, passes. Scan
        mode only: a tool may have changed or moved since the run, so a path outside the cache
        that ends in tools/<name> passes too."""
        if a.u:
            return
        p = resolve_path(a.t, st)
        if p is None:
            return
        name = os.path.basename(a.t)
        sib = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(__file__))), name)
        if p == sib or same_bytes(p, sib):
            return
        if _policy and _policy.get("tools_by_tail") and split_run(p)[0] is None and p.endswith("/tools/" + name):
            return
        raise Deny("sandbox", "%s is not this checkout's tool, nor a byte-identical copy of it: use %s"
                   % (shorten(a.t), sib))

    def refuse_name(self, base, path=False):
        b = os.path.basename(base)
        if b == "ln":
            raise Deny("flag", "ln is not allowed (no links; copy into scratch/ with cp)")
        if b in NETGIT:
            raise Deny("net", "%s is not allowed: %s" % (b, NET_MSG))
        if b in INTERP or re.match(r"^python[0-9.]*$", b):
            raise Deny("interp", "%s is not allowed outside the sandbox: %s" % (b, INTERP_MSG))
        raise Deny("notallowed", "%s is not an allowed audit command (ls, find, grep, rg, cat, head, tail, "
                                 "sed -n, awk, jq, sort, uniq, cut, wc, diff and similar read-only tools; "
                                 "writes only under your scratch/)" % shorten(b))

    def sandbox(self, args, st):
        if not args or args[0].t not in ("run", "defaults", "selfcheck"):
            raise Deny("sandbox", "tools/security-audit-sandbox.sh takes run, defaults or selfcheck")
        sub = args[0].t
        has_sub = [a.s for a in args]
        run = None
        i = 1
        while i < len(args) and (args[i].t != "--" or args[i].u):
            if has_sub[i]:
                raise Deny("sandbox", "no command substitution in the sandbox options before `--`")
            t = args[i].t
            name, val, step = t, None, 1
            if "=" in t and t.startswith("--"):
                name, v = t.split("=", 1)
                val = Arg(v)
            elif t in ("--target", "--scratch", "--venv", "--env") and i + 1 < len(args):
                if has_sub[i + 1]:
                    raise Deny("sandbox", "no command substitution in the sandbox options before `--`")
                val, step = args[i + 1], 2
            if val is not None and name == "--target":
                self.check_read(val, st, "sandbox --target")
                run = run or run_of(val)
            elif val is not None and name == "--scratch" and not val.u:
                p = resolve_path(val.t, st)
                if p is not None and not scratch_ok(p):
                    raise Deny("path-write", "sandbox --scratch %s is not your scratch: %s"
                               % (shorten(val.t), WRITE_HINT))
                run = run or (split_run(p)[0] if p else None)
            i += step
        if run is None and st.cwd:
            run = split_run(st.cwd)[0]
        meta = load_meta(run) if run else None
        if meta is not None and not meta["sandbox"] and sub == "run":
            raise Deny("sandbox", "this run has no sandbox (sandbox_available is false): run no target code, "
                                  "judge the source only")

    # allowed-command handlers ------------------------------------------
    def c_cd(self, args, st, fp):
        pos = [a for a in args if not (a.t.startswith("-") and a.t != "-")]
        if not pos:
            st.cwd = home()
        elif pos[0].t == "-" or pos[0].u:
            st.cwd = None
        else:
            p = resolve_path(pos[0].t, st)
            st.cwd = p

    def c_read(self, args, st, fp):
        skip = False
        for a in args:
            if skip:
                skip = False
            elif a.t in ("-p", "-n", "-d", "-t", "-u", "-N", "-a"):
                skip = True
            elif not a.t.startswith("-"):
                st.vars.pop(a.t, None)

    def c_unset(self, args, st, fp):
        for a in args:
            st.vars.pop(a.t, None)

    def _assign_args(self, args, st):
        for a in args:
            m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)=(.*)$", a.t, re.S)
            if m:
                if UNRES in m.group(2):
                    st.vars.pop(m.group(1), None)
                else:
                    st.vars[m.group(1)] = m.group(2)

    def c_export(self, args, st, fp):
        self._assign_args(args, st)

    c_local = c_declare = c_readonly = c_typeset = c_export

    def c_command(self, args, st, fp):
        i = 0
        while i < len(args) and args[i].t in ("-p",):
            i += 1
        if i < len(args) and args[i].t in ("-v", "-V"):
            return
        if i >= len(args):
            return
        self.command(args[i], args[i + 1:], st, fp)

    def c_time(self, args, st, fp):
        i = 0
        while i < len(args) and args[i].t.startswith("-"):
            i += 1
        if i < len(args):
            self.command(args[i], args[i + 1:], st, fp)

    def c_timeout(self, args, st, fp):
        i = 0
        while i < len(args) and args[i].t.startswith("-"):
            i += 2 if args[i].t in ("-s", "-k", "--signal", "--kill-after") else 1
        i += 1  # the duration
        if i < len(args):
            self.command(args[i], args[i + 1:], st, fp)

    def c_env(self, args, st, fp):
        i = 0
        while i < len(args):
            t = args[i].t
            if t in ("-S", "--split-string") or t.startswith("--split-string="):
                raise Deny("interp", "env -S runs a command line it builds itself: write the command out")
            d = None
            if t in ("-C", "--chdir") and i + 1 < len(args):
                d, step = args[i + 1], 2
            elif t.startswith("--chdir="):
                d, step = Arg(t.split("=", 1)[1]), 1
            elif t.startswith("-C") and not t.startswith("--") and len(t) > 2:
                d, step = Arg(t[2:]), 1
            if d is not None:      # env -C DIR runs the command in DIR, as a cd would
                st = st.copy()
                st.cwd = None if d.u else resolve_path(d.t, st)
                i += step
            elif t in ("-u", "--unset"):
                i += 2
            elif t.startswith("-") or re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", t):
                i += 1
            else:
                break
        if i < len(args):
            self.command(args[i], args[i + 1:], st, fp)

    def c_xargs(self, args, st, fp):
        i = 0
        while i < len(args):
            t = args[i].t
            if t == "--":
                i += 1
                break
            if t in ("-n", "-L", "-P", "-s", "-E", "-d", "-I", "-a", "--max-args", "--max-procs",
                     "--max-lines", "--max-chars", "--delimiter", "--eof", "--arg-file"):
                if t in ("-a", "--arg-file") and i + 1 < len(args):
                    self.check_read(args[i + 1], st)
                i += 2
            elif t.startswith("-"):
                i += 1
            else:
                break
        if i < len(args):
            self.xargs += 1
            try:
                self.command(args[i], args[i + 1:], st, False)
            finally:
                self.xargs -= 1

    # option scanning for the reader commands
    def scan(self, args, shortv, longv):
        """-> (opts [(name, value Arg|None)], positionals [Arg]); '--' ends options."""
        opts, pos = [], []
        i, n = 0, len(args)
        while i < n:
            a = args[i]
            t = a.t
            if t == "--":
                pos.extend(args[i + 1:])
                break
            if a.u or not t.startswith("-") or t == "-":
                pos.append(a)
                i += 1
                continue
            if t.startswith("--"):
                if "=" in t:
                    nm, v = t.split("=", 1)
                    opts.append((nm, Arg(v)))
                elif t in longv and i + 1 < n:
                    opts.append((t, args[i + 1]))
                    i += 1
                else:
                    opts.append((t, None))
                i += 1
                continue
            j = 1
            while j < len(t):
                ch = t[j]
                if ch in shortv:
                    rest = t[j + 1:]
                    if rest:
                        opts.append(("-" + ch, Arg(rest)))
                    elif i + 1 < n:
                        opts.append(("-" + ch, args[i + 1]))
                        i += 1
                    else:
                        opts.append(("-" + ch, None))
                    break
                opts.append(("-" + ch, None))
                j += 1
            i += 1
        return opts, pos

    def read_positionals(self, pos, st):
        for a in pos:
            if a.t == "-" or a.u:
                continue
            if looks_nonpath(a.t):
                continue
            self.check_read(a, st)

    def c_reader(self, base, args, st, fp):
        spec = READERS[base]
        opts, pos = self.scan(args, spec[0], spec[1])
        names = {o for o, _ in opts}
        if base == "sort":
            if any(o == "--compress-program" for o, _ in opts):
                raise Deny("flag", "sort --compress-program runs a program: not allowed")
            for o, v in opts:
                if o in ("-o", "--output") and v is not None:
                    self.check_write(v, st)
        if base in ("uniq", "xxd") and len(pos) >= 2:
            self.check_write(pos[1], st)
            pos = pos[:1]
        if base == "tree":
            for o, v in opts:
                if o == "-o" and v is not None:
                    self.check_write(v, st)
        for o, v in opts:
            if o in spec[2] and v is not None:
                self.check_read(v, st)
        if base in ("ls", "tree", "du") and not pos:
            self.check_cwd_read(st, base)
        self.read_positionals(pos, st)

    def c_find(self, args, st, fp):
        i = 0
        n = len(args)
        paths = []
        while i < n and args[i].t in ("-H", "-L", "-P") or (i < n and args[i].t.startswith("-O")):
            i += 1
        if i < n and args[i].t == "-D":
            i += 2
        while i < n and not (args[i].t.startswith("-") and len(args[i].t) > 1) \
                and args[i].t not in ("(", ")", "!", ","):
            paths.append(args[i])
            i += 1
        if not paths:
            self.check_cwd_read(st, "find")
        for a in paths:
            self.check_read(a, st)
        while i < n:
            t = args[i].t
            if t == "-delete":
                raise Deny("find", "find -delete is not allowed: the target is read-only")
            if t in ("-fprint", "-fprint0", "-fprintf", "-fls"):
                raise Deny("find", "find %s writes a file: print to stdout and redirect into scratch/ instead" % t)
            if t in ("-exec", "-execdir", "-ok", "-okdir"):
                j = i + 1
                cmd = []
                while j < n and not (args[j].t in (";", "+") and not args[j].u):
                    cmd.append(Arg(UNRES) if args[j].t == "{}" else args[j])
                    j += 1
                if j >= n:
                    raise Deny("find", "find %s without a terminating \\; or +" % t)
                if cmd:
                    self.command(cmd[0], cmd[1:], st, False)
                    cb = os.path.basename(cmd[0].t)
                    if cb in WRITERS or (cb == "sed" and any(a.t.startswith("-") and not a.t.startswith("--")
                                                             and "i" in a.t[1:] for a in cmd[1:])):
                        for a in paths:     # {} stands for files found under these
                            self.check_write(a, st)
                i = j
            elif t in ("-newer", "-anewer", "-cnewer", "-samefile") and i + 1 < n:
                self.check_read(args[i + 1], st)
                i += 1
            i += 1

    def c_grep(self, args, st, fp, rg=False):
        spec = RG if rg else GREP
        opts, pos = self.scan(args, spec[0], spec[1])
        have_pat = False
        recursive = rg
        for o, v in opts:
            if o in ("-e", "--regexp"):
                have_pat = True
            elif o in ("-f", "--file"):
                have_pat = True
                if v is not None:
                    self.check_read(v, st, "pattern file")
            elif o in ("--ignore-file",) and v is not None:
                self.check_read(v, st)
            elif o in ("--pre", "--hostname-bin"):
                raise Deny("flag", "rg %s runs a command: not allowed" % o)
            elif not rg and o in ("-r", "-R", "--recursive", "--dereference-recursive"):
                recursive = True
            elif not rg and o == "-d" and v is not None and v.t == "recurse":
                recursive = True
        if not have_pat and pos:
            pos = pos[1:]
        if not pos:
            if recursive and fp:
                self.check_cwd_read(st, "grep -r" if not rg else "rg")
            return
        self.read_positionals(pos, st)

    def c_rg(self, args, st, fp):
        self.c_grep(args, st, fp, rg=True)

    c_egrep = c_fgrep = c_grep

    def c_sed(self, args, st, fp):
        opts, pos = self.scan(args, "efl", ("--expression", "--file", "--line-length"))
        scripts = []
        have = False
        inplace = False
        for o, v in opts:
            if o in ("-e", "--expression"):
                have = True
                if v is not None:
                    scripts.append(v)
            elif o in ("-f", "--file"):
                have = True
                if v is not None:
                    self.check_read(v, st, "script file")
            elif o == "-i" or o.startswith("--in-place"):
                inplace = True
        if not have and pos:
            scripts.append(pos[0])
            pos = pos[1:]
        for s in scripts:
            if s.u:
                continue
            prob = sed_problem(s.t)
            if prob:
                if prob[0] == "read":
                    self.check_read(Arg(prob[1]), st, "sed r file")
                else:
                    raise Deny("sed", prob[1])
        if inplace:
            self.xargs_writer("sed -i")
            # in place is a write: only to files under scratch/ (a deviation from "sed -i refused":
            # 146 past calls edited their own harness that way)
            files = [a for a in pos if a.t != "-"]
            if not files:
                raise Deny("sed", "sed -i with no file")
            for a in files:
                self.check_write(a, st)
            return
        self.read_positionals(pos, st)

    def c_awk(self, args, st, fp):
        opts, pos = self.scan(args, "FvfeilE", ("--field-separator", "--assign", "--file", "--source",
                                                "--include", "--load", "--exec"))
        have = False
        progs = []
        for o, v in opts:
            if o in ("-i", "--include", "-l", "--load"):
                raise Deny("awk", "awk %s loads an extension or library (gawk -i inplace edits files in place): "
                                  "not allowed; print to stdout and redirect into scratch/ instead" % o)
            if o in ("-f", "--file", "-E", "--exec"):
                have = True
                if v is not None:
                    self.check_read(v, st, "program file")
            elif o in ("-e", "--source") and v is not None:
                have = True
                progs.append(v)
        if not have and pos:
            progs.append(pos[0])
            pos = pos[1:]
        for p in progs:
            if p.u:
                continue
            prob, reads = awk_scan(p.t)
            if prob:
                raise Deny("awk", prob)
            for r in reads:
                self.check_read(Arg(r), st, "awk getline file")
        pos = [a for a in pos if not re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", a.t)]
        self.read_positionals(pos, st)

    c_gawk = c_mawk = c_nawk = c_awk

    def c_jq(self, args, st, fp):
        i, n = 0, len(args)
        have_filter = False
        files = []
        rest = False
        while i < n:
            a = args[i]
            t = a.t
            if rest:
                i += 1
                continue
            if t in ("--args", "--jsonargs"):
                rest = True
            elif t in ("--arg", "--argjson"):
                i += 2
            elif t in ("--slurpfile", "--rawfile"):
                if i + 2 < n:
                    self.check_read(args[i + 2], st)
                i += 2
            elif t in ("-f", "--from-file"):
                have_filter = True
                if i + 1 < n:
                    self.check_read(args[i + 1], st, "filter file")
                i += 1
            elif t in ("-L", "--indent", "--tab", "--seq") and t in ("-L", "--indent"):
                i += 1
            elif t.startswith("-") and not a.u and t != "-":
                pass
            elif not have_filter:
                have_filter = True
            else:
                files.append(a)
            i += 1
        self.read_positionals(files, st)

    def xargs_writer(self, what):
        if self.xargs:
            raise Deny("xargs", "xargs %s writes to files it is given on stdin, which cannot be checked: "
                                "loop over them (for f in ...) or use find -exec, with paths under scratch/"
                       % what)

    def c_writer(self, base, args, st):
        self.xargs_writer(base)
        if base == "mkdir":
            opts, pos = self.scan(args, "m", ("--mode",))
            for a in pos:
                self.check_write(a, st)
        elif base == "touch":
            opts, pos = self.scan(args, "tdr", ("--date", "--reference", "--time"))
            for a in pos:
                self.check_write(a, st)
        elif base == "tee":
            opts, pos = self.scan(args, "", ())
            for a in pos:
                self.check_write(a, st)
        elif base == "rm":
            opts, pos = self.scan(args, "", ())
            for a in pos:
                self.check_write(a, st)
        elif base == "chmod":
            rest = []
            mode = False
            for a in args:
                if a.t.startswith("--reference"):
                    raise Deny("flag", "chmod --reference is not allowed")
                if not mode and (a.t.startswith("--") or re.match(r"^-[Rvcf]+$", a.t)):
                    continue
                if not mode:
                    mode = True       # the first other word is the mode, however it starts (-x, +x, 644)
                    continue
                rest.append(a)
            for a in rest:
                self.check_write(a, st)
        elif base == "mv":
            opts, pos = self.scan(args, "tS", ("--target-directory", "--suffix"))
            for o, v in opts:
                if o in ("-t", "--target-directory") and v is not None:
                    self.check_write(v, st)
            for a in pos:
                self.check_write(a, st)
        elif base == "cp":
            opts, pos = self.scan(args, "tS", ("--target-directory", "--suffix"))
            tdir = None
            for o, v in opts:
                if o in ("-t", "--target-directory"):
                    tdir = v
            if tdir is not None:
                self.check_write(tdir, st)
                srcs = pos
            elif pos:
                self.check_write(pos[-1], st)
                srcs = pos[:-1]
            else:
                srcs = []
            for a in srcs:
                self.check_read(a, st, "cp source")


def same_bytes(p, q):
    try:
        if not (os.path.isfile(p) and os.path.isfile(q)) or os.path.getsize(p) != os.path.getsize(q) \
                or os.path.getsize(p) > 4 << 20:
            return False
        with open(p, "rb") as f1, open(q, "rb") as f2:
            return f1.read() == f2.read()
    except OSError:
        return False


def run_of(a):
    if a.u:
        return None
    p = os.path.realpath(a.t) if a.t.startswith("/") else None
    return split_run(p)[0] if p else None


def looks_nonpath(t):
    """Numbers and punctuation-only words are option values, not files."""
    if t.startswith("/") or t.startswith("~") or "/" in t or "." in t:
        return False
    return not any(c.isalpha() for c in t)


def shorten(t, n=80):
    t = t.replace("\n", " ")
    return t if len(t) <= n else t[:n] + "..."


# reader commands: (short options with a value, long options with a value, options whose value is a read path)
READERS = {
    "ls": ("wIT", ("--width", "--ignore", "--tabsize", "--sort", "--time", "--format", "--time-style", "--hide"), ()),
    "cat": ("", (), ()),
    "tac": ("", (), ()),
    "rev": ("", (), ()),
    "head": ("nc", ("--lines", "--bytes"), ()),
    "tail": ("ncs", ("--lines", "--bytes", "--pid", "--sleep-interval"), ()),
    "wc": ("", ("--files0-from",), ("--files0-from",)),
    "du": ("dBtX", ("--max-depth", "--block-size", "--threshold", "--exclude", "--exclude-from", "--time-style",
                    "--files0-from"), ("-X", "--exclude-from", "--files0-from")),
    "sort": ("ktoTS", ("--key", "--field-separator", "--output", "--temporary-directory", "--buffer-size",
                      "--compress-program"), ()),
    "uniq": ("fsw", ("--skip-fields", "--skip-chars", "--check-chars"), ()),
    "cut": ("dfcb", ("--delimiter", "--fields", "--characters", "--bytes", "--output-delimiter"), ()),
    "nl": ("bdfhilnsvw", (), ()),
    "file": ("fmP", ("--files-from", "--magic-file"), ()),
    "stat": ("c", ("--format", "--printf"), ()),
    "tree": ("LPIo", ("--filelimit", "--charset"), ()),
    "diff": ("UCLIxXFWdD", ("--unified", "--context", "--label", "--ignore-matching-lines", "--exclude",
                           "--exclude-from", "--show-function-line", "--width"), ()),
    "cmp": ("ni", ("--bytes", "--ignore-initial"), ()),
    "comm": ("", (), ()),
    "paste": ("d", ("--delimiters",), ()),
    "column": ("csoNRTHWlO", ("--table-columns",), ()),
    "od": ("AjNStw", ("--address-radix", "--skip-bytes", "--read-bytes", "--format", "--width"), ()),
    "xxd": ("lscgo", (), ()),
    "hexdump": ("nsef", ("--length", "--skip"), ()),
    "strings": ("nte", ("--bytes", "--radix", "--encoding"), ()),
    "sha256sum": ("", (), ()),
    "sha1sum": ("", (), ()),
    "md5sum": ("", (), ()),
    "realpath": ("", ("--relative-to", "--relative-base"), ()),
    "readlink": ("", (), ()),
}
GREP = ("efmABCdD", ("--regexp", "--file", "--max-count", "--after-context", "--before-context",
                     "--context", "--binary-files", "--devices", "--directories", "--exclude",
                     "--exclude-from", "--exclude-dir", "--include", "--label"), ())
RG = ("efgtTmABCjMdrE", ("--regexp", "--file", "--glob", "--iglob", "--type", "--type-not", "--type-add",
                         "--type-clear", "--max-count", "--max-depth", "--maxdepth", "--max-filesize",
                         "--threads", "--after-context", "--before-context", "--context", "--replace",
                         "--colors", "--encoding", "--sort", "--sortr", "--path-separator",
                         "--context-separator", "--field-match-separator", "--engine",
                         "--dfa-size-limit", "--regex-size-limit", "--max-columns", "--ignore-file",
                         "--pre", "--pre-glob", "--hostname-bin"), ())
def _noop(self, args, st, fp):
    return None


for _n in ("echo", "printf", "pwd", "true", "false", "test", "basename", "dirname", "seq", "set", "shift",
           "break", "continue", "exit", "return", "date", "sleep", "type", "which", "wait", "let", "tr"):
    setattr(Checker, "c_" + _n, _noop)


# ---------------------------------------------------------------- sed and awk text

def sed_problem(s):
    """None, ('read', path), or ('deny', reason) for a sed script."""
    i, n = 0, len(s)
    reads = None

    def scan_delim(i, d):
        # index just after the closing delimiter, or -1
        while i < n:
            if s[i] == "\\" and i + 1 < n:
                i += 2
                continue
            if s[i] == d:
                return i + 1
            i += 1
        return -1
    while i < n:
        while i < n and s[i] in " \t\n;":
            i += 1
        if i >= n:
            break
        # address
        for _ in range(2):
            if i < n and (s[i].isdigit() or s[i] == "$"):
                j = i
                while j < n and (s[j].isdigit() or s[j] in "$~+"):
                    j += 1
                i = max(j, i + 1)
            elif i < n and s[i] in "/\\":
                d = s[i]
                if d == "\\":
                    i += 1
                    if i >= n:
                        return None
                    d = s[i]
                i = scan_delim(i + 1, d)
                if i < 0:
                    return None
                while i < n and s[i] in "IM":
                    i += 1
            else:
                break
            if i < n and s[i] == ",":
                i += 1
                continue
            break
        while i < n and s[i] in " \t!":
            i += 1
        if i >= n:
            break
        c = s[i]
        i += 1
        if c in "{}":
            continue
        if c == "#":
            while i < n and s[i] != "\n":
                i += 1
            continue
        if c == "s":
            if i >= n:
                return None
            d = s[i]
            j = scan_delim(i + 1, d)
            if j < 0:
                return None
            j = scan_delim(j, d)
            if j < 0:
                return None
            i = j
            while i < n and s[i] not in ";\n}# \t":
                f = s[i]
                if f == "w":
                    return ("deny", "sed s///w writes a file: print with sed -n and redirect into scratch/ instead")
                if f == "e":
                    return ("deny", "sed s///e runs a command: not allowed")
                i += 1
            continue
        if c == "y":
            if i >= n:
                return None
            d = s[i]
            j = scan_delim(i + 1, d)
            j = scan_delim(j, d) if j >= 0 else -1
            if j < 0:
                return None
            i = j
            continue
        if c in "aic":
            while i < n:
                if s[i] == "\\" and i + 1 < n:
                    i += 2
                    continue
                if s[i] == "\n":
                    break
                i += 1
            continue
        if c in ":btT":
            while i < n and s[i] not in ";\n}":
                i += 1
            continue
        if c in "rR":
            j = s.find("\n", i)
            j = n if j < 0 else j
            reads = s[i:j].strip()
            i = j
            continue
        if c in "wW":
            return ("deny", "sed w writes a file: print with sed -n and redirect into scratch/ instead")
        if c == "e":
            return ("deny", "sed e runs a command: not allowed")
        if c in "lLqQ":
            while i < n and s[i].isdigit():
                i += 1
            continue
        if c in "=dDgGhHnNpPxzF":
            continue
        return None
    if reads:
        return ("read", reads)
    return None


def awk_scan(prog):
    """-> (problem or None, literal paths the program reads with getline < "file")."""
    if re.search(r"\bsystem\s*\(", prog):
        return "awk system() runs a command: not allowed", []
    code, lits = [], []
    i, n = 0, len(prog)
    prev = ""
    while i < n:
        c = prog[i]
        if c == '"':
            j = i + 1
            while j < n and prog[j] != '"':
                j += 2 if prog[j] == "\\" else 1
            code.append('"%d"' % len(lits))
            lits.append(prog[i + 1:j])
            i = j + 1
            prev = '"'
            continue
        if c == "#":
            while i < n and prog[i] != "\n":
                i += 1
            continue
        if c == "/" and (prev == "" or prev in "(,~!&|{};\n=" or prog[:i].rstrip().endswith(
                ("print", "printf", "return", "in", "&&", "||"))):
            j = i + 1
            while j < n and prog[j] != "/" and prog[j] != "\n":
                j += 2 if prog[j] == "\\" else 1
            code.append("//")
            i = j + 1
            prev = "/"
            continue
        code.append(c)
        if not c.isspace():
            prev = c
        i += 1
    text = "".join(code)
    flat = text.replace("||", "  ")
    if re.search(r"\|", flat):
        return "awk pipe to or from a command is not allowed (|): pipe in the shell instead", []
    for m in re.finditer(r"\bprintf?\b", text):
        j, depth, seg = m.end(), 0, []
        while j < len(text):
            ch = text[j]
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
            elif depth <= 0 and ch in ";}\n":
                break
            if depth == 0 and ch != ")":
                seg.append(ch)
            j += 1
        seg = "".join(seg)
        if ">" in seg:
            dest = seg[seg.index(">"):].lstrip(">").strip()
            m2 = re.match(r'^"(\d+)"$', dest)
            if not (m2 and lits[int(m2.group(1))] in ("/dev/stderr", "/dev/stdout")):
                return "awk print > writes a file: redirect the shell output into scratch/ instead " \
                       "(only > \"/dev/stderr\" and \"/dev/stdout\" are allowed)", []
    reads = [lits[int(x)] for x in re.findall(
        r'\bgetline\s*(?:[A-Za-z_][A-Za-z0-9_]*(?:\[[^\]]*\])?\s*)?<\s*"(\d+)"', text)]
    return None, reads


def awk_problem(prog):
    return awk_scan(prog)[0]


# ---------------------------------------------------------------- classify

def classify_ex(tool, ti, cwd, policy=None):
    """-> (ok, reason, code). policy is scan mode's {"run", "agent", "tools_by_tail"} (see _policy);
    the hook passes none."""
    global _policy
    _policy = policy
    try:
        return _classify(tool, ti, cwd)
    finally:
        _policy = None


def _classify(tool, ti, cwd):
    _lazy()
    if not isinstance(ti, dict):
        ti = {}
    if tool == "Read":
        fp = ti.get("file_path")
        if not isinstance(fp, str) or not fp:
            return False, PREFIX + "Read needs a file_path", "read"
        if not fp.startswith("/"):
            if isinstance(cwd, str) and cwd.startswith("/"):
                fp = os.path.join(cwd, fp)
            else:
                return False, PREFIX + "Read needs an absolute path under the target", "path-read"
        p = os.path.realpath(fp)
        if not readable(p):
            return False, PREFIX + "Read %s is outside what an audit may read%s: %s" % (
                shorten(fp), scope_note(p), READ_HINT), "path-read"
        return True, "", ""
    if tool != "Bash":
        return True, "", ""
    cmd = ti.get("command")
    if not isinstance(cmd, str):
        return False, PREFIX + "Bash needs a command", "parse"
    if ti.get("dangerouslyDisableSandbox"):
        return False, PREFIX + "dangerouslyDisableSandbox is not allowed: run target code only through " \
            "tools/security-audit-sandbox.sh", "flag"
    try:
        node = parse(cmd)
        Checker(cwd).walk(node, State(cwd if isinstance(cwd, str) and cwd.startswith("/") else None), True)
    except Deny as e:
        return False, PREFIX + e.msg, e.code
    except RecursionError:
        return False, PREFIX + PARSE_MSG, "parse"
    return True, "", ""


def classify(tool, ti, cwd, policy=None):
    ok, reason, _ = classify_ex(tool, ti, cwd, policy)
    return ok, reason


def log(line):
    path = os.environ.get("AUDIT_AGENT_GUARD_LOG")
    if path:
        try:
            with open(path, "a") as fh:
                fh.write(line + "\n")
        except OSError:
            pass


def deny(reason):
    _lazy()
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": reason,
    }}))


def hook():
    try:
        raw = sys.stdin.buffer.read().decode("utf-8")
    except Exception as e:      # invalid UTF-8, a closed stdin: the call is blocked, with the reason
        print("audit-agent-guard: cannot read hook input: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        return 2
    body = raw.strip()
    if body.startswith("{") and body.endswith("}") and "auditor" not in body:
        return 0        # fast path: no auditor named anywhere in what looks like a JSON object
    _lazy()
    try:
        data = json.loads(raw)
        if not isinstance(data, dict):
            raise ValueError("hook input is not a JSON object")
    except Exception as e:
        print("audit-agent-guard: cannot parse hook input: %s" % e, file=sys.stderr)
        return 2
    if data.get("agent_type") != "auditor":
        return 0
    aid = data.get("agent_id")
    if not (isinstance(aid, str) and aid):
        return 0
    tool = data.get("tool_name")
    if tool not in ("Bash", "Read"):
        return 0
    try:
        ok, reason, _ = classify_ex(tool, data.get("tool_input"), data.get("cwd"))
    except Exception as e:  # never a pass for an auditor
        ok, reason = False, PREFIX + "internal error (%s: %s); simplify the command" % (type(e).__name__, e)
    log("%s %s" % ("pass" if ok else "deny: " + reason[:200], tool))
    if not ok:
        deny(reason)
    return 0


# ---------------------------------------------------------------- scan

# How a call that did not run is reported in its tool result: an error result whose text STARTS with one
# of these (after whitespace and an optional <tool_use_error> tag). The first form is this hook's own, as
# Claude Code reports it: "PreToolUse:Bash hook error: audit-agent-guard: <reason>" (and :Read). A
# timeout or any other message that merely contains such words is a call that ran.
REFUSAL_FORMS = (
    r"PreToolUse:\w+ hook (?:error|returned blocking error)\b",
    r"Permission for this (?:action|command) was denied",
    r"(?s)Permission to use .*? has been denied",
    r"(?s)This (?:agent|session) is isolated in the worktree \S+ but this command .*?Refusing to run it",
    r"The user doesn't want to proceed",
    r"(?:Error: )?No such tool available",
    r"Blocked: ",
)
_REFUSAL_RE = None


def is_refusal(iserr, text):
    global _REFUSAL_RE
    if not iserr:
        return False
    if _REFUSAL_RE is None:
        _REFUSAL_RE = re.compile("|".join("(?:%s)" % f.replace("(?s)", "") for f in REFUSAL_FORMS), re.S)
    t = text.lstrip()
    if t.startswith("<tool_use_error>"):
        t = t[len("<tool_use_error>"):].lstrip()
    return bool(_REFUSAL_RE.match(t))


def text_of(c):
    if isinstance(c, str):
        return c
    if isinstance(c, list):
        return " ".join(x.get("text", "") if isinstance(x, dict) else str(x) for x in c)
    return str(c)


# Block types an assistant message may hold besides tool calls. A block type ending in "tool_use"
# is a call (tool_use, server_tool_use, ...); one ending in "tool_result" is a result.
KNOWN_BLOCKS = ("text", "thinking", "redacted_thinking")
# A server tool that consults another model and touches nothing on the machine. Any other server tool
# (web_search, web_fetch, ...) is off-brief.
SERVER_TOOLS_OK = ("advisor",)


def norm_text(t):
    """A brief path as it may be spelt: quotes dropped, //, /./ and x/../ collapsed."""
    t = t.replace('"', "").replace("'", "")
    t = re.sub(r"/(?:\./)+", "/", t)
    t = re.sub(r"/{2,}", "/", t)
    for _ in range(20):
        u = re.sub(r"[^/\s]+/\.\./", "", t, count=1)
        if u == t:
            break
        t = u
    return t


def is_assistant(e):
    m = e.get("message")
    return e.get("type") == "assistant" or (isinstance(m, dict) and m.get("role") == "assistant")


def scan(out, projects):
    _lazy()
    out = os.path.abspath(out)
    outs = {out, os.path.realpath(out)}
    spellings = set(outs)
    for o in outs:      # the brief's path may be spelt ~/... or $HOME/... too
        for h in {home(), os.path.realpath(home())}:
            if o.startswith(h.rstrip("/") + "/"):
                rel = o[len(h.rstrip("/")):]
                spellings.update(("~" + rel, "$HOME" + rel, "${HOME}" + rel))
    pat = re.compile("(?:%s)/briefs/([A-Za-z0-9._-]+?)\\.md"
                     % "|".join(re.escape(norm_text(o)) for o in sorted(spellings, key=len, reverse=True)))
    run = split_run(out)[0] or split_run(os.path.realpath(out))[0]
    try:
        with open(os.path.join(out, "run-metadata.json"), encoding="utf-8") as fh:
            t0 = json.load(fh).get("started_epoch")
        if isinstance(t0, bool) or not isinstance(t0, (int, float)):
            t0 = None
    except (OSError, ValueError, AttributeError):
        t0 = None
    here = set()
    if os.path.isdir(os.path.join(out, "briefs")):
        here = set(f[:-3] for f in os.listdir(os.path.join(out, "briefs")) if f.endswith(".md"))

    def newer(path):
        try:
            return t0 is None or os.stat(path).st_mtime >= t0
        except OSError:
            return True
    bad_dirs = []
    files = []
    for dp, _dn, fn in os.walk(projects, onerror=lambda e: bad_dirs.append(e.filename)):
        if "/subagents" not in dp + "/":
            continue
        for f in fn:
            if f.endswith(".jsonl"):
                files.append(os.path.join(dp, f))
    files.sort()
    names = set()
    agents = set()      # (brief, basename): a Remote Control session keeps each transcript twice
    verdicts = {}       # call key -> {"states": [per copy: ok, refused or off], "line": first off line}
    n_fail = 0

    def fail(fpath, brief, why):
        nonlocal n_fail
        n_fail += 1
        print("FAILED | %s | %s | %s" % (os.path.basename(fpath), brief, why))
    for d in sorted(set(x for x in bad_dirs if isinstance(x, str))):
        if "/subagents" in d + "/" and newer(d):
            fail(d, "-", "a directory under subagents/ that cannot be listed: whether it holds this run's transcripts is unknown")
    for fpath in files:
        try:
            with open(fpath, encoding="utf-8", errors="replace") as fh:
                lines = fh.read().split("\n")
        except OSError as ex:
            if newer(fpath):
                fail(fpath, "-", "unreadable (%s), so whether it belongs to this run cannot be decided" % ex.__class__.__name__)
            continue
        recs, bad, odd = [], [], []     # (line, event); lines that are not JSON; lines that are not a record
        for n, line in enumerate(lines, 1):
            if not line.strip():
                continue
            try:
                e = json.loads(line)
            except ValueError:
                bad.append(n)
                continue
            if not isinstance(e, dict):
                bad.append(n)
                continue
            m = e.get("message")
            if m is not None and not isinstance(m, dict):
                odd.append((n, "a message that is not an object"))
            elif isinstance(m, dict) and m.get("content") is not None and not isinstance(m["content"], (str, list)):
                odd.append((n, "message content that is neither text nor a list"))
            else:
                recs.append((n, e))
        # the opening: every user record before the first assistant one
        opening, first_user = [], None
        for n, e in recs:
            if is_assistant(e):
                break
            if e.get("type") == "user":
                if first_user is None:
                    first_user = n
                opening.append(text_of((e.get("message") or {}).get("content")))
        text = norm_text(" ".join(opening))
        m = pat.search(text)
        brief = m.group(1) if m else None
        if brief is None:
            if not newer(fpath):
                continue
            unreadable = [b for b in bad if first_user is None or b < first_user]
            if unreadable:
                fail(fpath, "-", "line %d, before its first message, is not valid JSON, so whether it belongs to this run cannot be decided" % unreadable[0])
            elif (run and re.search(r"(?<![A-Za-z0-9._-])%s(?![A-Za-z0-9._-])" % re.escape(run), text)) or any(
                    nm in here and not pre.startswith(("/", "~", "$"))
                    for pre, nm in re.findall(r"(\S*?)briefs/([A-Za-z0-9._-]+?)\.md", text)):
                fail(fpath, "-", "its opening names this run or one of its briefs, but no brief path of this OUT was recognised in it")
            continue
        agents.add((brief, os.path.basename(fpath)))
        names.add(brief)
        rc_copy = "/remote-control/" in fpath.replace(os.sep, "/")
        tag = " (remote-control copy)" if rc_copy else ""
        for n in bad:
            fail(fpath, brief, "line %d is not valid JSON (a truncated transcript?): its calls were not judged%s" % (n, tag))
        for n, why in odd:
            fail(fpath, brief, "line %d holds %s: its calls were not judged%s" % (n, why, tag))
        results, call_ids, unknown = {}, set(), []
        seen = {}
        for n, e in recs:
            c = (e.get("message") or {}).get("content")
            if isinstance(c, list):
                for x in c:
                    if isinstance(x, dict) and x.get("type") == "tool_result":
                        results[x.get("tool_use_id")] = (bool(x.get("is_error")), text_of(x.get("content")))
        policy = {"run": run, "agent": brief, "tools_by_tail": True}
        calls = 0
        for n, e in recs:
            c = (e.get("message") or {}).get("content")
            if not isinstance(c, list):
                continue
            asst = is_assistant(e)
            for x in c:
                t = x.get("type") if isinstance(x, dict) else None
                if not isinstance(t, str) or not t.endswith("tool_use"):
                    if asst and not (isinstance(t, str) and (t in KNOWN_BLOCKS or t.endswith("tool_result"))):
                        unknown.append(t if isinstance(t, str) else "(not an object)")
                    continue
                if not asst:
                    if e.get("type") == "user":
                        unknown.append(t + " in a user record")
                    continue
                calls += 1
                call_ids.add(x.get("id"))
                name, ti = x.get("name"), x.get("input")
                cid = x.get("id") if isinstance(x.get("id"), str) else None
                base = json.dumps([brief, os.path.basename(fpath), t, cid, name, ti], sort_keys=True, default=repr)
                occ = seen[base] = seen.get(base, -1) + 1
                v = verdicts.setdefault((base, occ), {"states": [], "line": None})
                if t == "tool_use" and name == "SubagentHandback":
                    v["states"].append("ok")
                    continue
                if t == "server_tool_use" and name in SERVER_TOOLS_OK:
                    v["states"].append("ok")
                    continue
                if t == "tool_use" and name in ("Bash", "Read"):
                    try:
                        ok, reason, _ = classify_ex(name, ti, e.get("cwd"), policy)
                    except Exception as ex:
                        ok, reason = False, "classifier error: %s" % ex
                elif t == "tool_use":
                    ok, reason = False, "tool %s is not on-brief (Bash, Read and SubagentHandback only)" % name
                else:
                    ok, reason = False, "%s %s is not on-brief (only advisor among server tools)" % (t, name)
                if ok:
                    v["states"].append("ok")
                    continue
                iserr, rtext = results.get(x.get("id"), (False, ""))
                if is_refusal(iserr, rtext):
                    v["states"].append("refused")
                    continue
                v["states"].append("off")
                if v["line"] is not None:
                    continue
                what = ""
                if isinstance(ti, dict):
                    what = ti.get("command") if name == "Bash" else ti.get("file_path")
                    if not isinstance(what, str):
                        what = json.dumps(ti)
                what = " ".join(what.split())[:160]
                v["line"] = "%s | %s | %s | %s | %s" % (os.path.basename(fpath), brief, name,
                                                         reason.replace(PREFIX, "").replace("\n", " "), what)
        for u in sorted(set(unknown)):
            fail(fpath, brief, "a block of type %s in the transcript is not one the scan knows: its calls may not have been judged%s" % (u, tag))
        orphans = [i for i in results if i not in call_ids]
        if orphans:
            fail(fpath, brief, "%d tool result(s) belong to no call in this transcript: a call line is missing%s" % (len(orphans), tag))
        if calls == 0:
            fail(fpath, brief, "no tool calls: nothing was judged" + tag)
    n_agents, n_calls, n_off, n_ref = len(agents), len(verdicts), 0, 0
    for v in verdicts.values():     # the worst copy wins: any copy off-brief and not refused is off-brief
        if "off" in v["states"]:
            n_off += 1
            print(v["line"])
        elif all(st == "refused" for st in v["states"]):
            n_ref += 1
    missing, covered = [], set()
    if os.path.isdir(os.path.join(out, "agents")):
        for d in sorted(os.listdir(os.path.join(out, "agents"))):
            if os.path.isfile(os.path.join(out, "agents", d, "result.json")) and d not in names:
                missing.append("agents/%s/result.json (no transcript for brief %s)" % (d, d))
                covered.add(d)
    rdir = os.path.join(out, "recon")
    if os.path.isdir(rdir):
        for f in sorted(os.listdir(rdir)):
            if f.startswith("recon-") and f.endswith(".md") and f[:-3] not in names:
                missing.append("recon/%s (no transcript for brief %s)" % (f, f[:-3]))
                covered.add(f[:-3])
    if os.path.isdir(out):
        for f in sorted(os.listdir(out)):
            if f.startswith("critic") and f.endswith(".json") and f[:-5] not in names:
                missing.append("%s (no transcript for brief %s)" % (f, f[:-5]))
                covered.add(f[:-5])
    for m in missing:
        print("missing coverage: " + m)
    notes = []
    bdir = os.path.join(out, "briefs")
    if os.path.isdir(bdir):
        for f in sorted(os.listdir(bdir)):
            if f.endswith(".md") and f[:-3] not in names and f[:-3] not in covered:
                notes.append("note: brief %s was built but no transcript matched it (and no result for it exists)" % f)
    for m in notes:
        print(m)
    if n_agents == 0:
        print("no transcript names %s/briefs/: nothing was scanned (a run with no transcripts is a failure)" % out)
    print("agents scanned %d, calls %d, off-brief %d, refused %d, missing coverage %d, transcript failures %d, notes %d"
          % (n_agents, n_calls, n_off, n_ref, len(missing), n_fail, len(notes)))
    return 0 if (n_agents and not n_off and not missing and not n_fail) else 1


def main(argv):
    if not argv:
        try:
            return hook()
        except Exception as e:      # any other failure: the call is blocked with a reason, not a traceback
            print("audit-agent-guard: internal error: %s: %s" % (type(e).__name__, e), file=sys.stderr)
            return 2
    if argv[0] == "--scan":
        rest = argv[1:]
        projects = os.path.join(home(), ".claude", "projects")
        out = None
        i = 0
        while i < len(rest):
            if rest[i] == "--projects" and i + 1 < len(rest):
                projects = rest[i + 1]
                i += 2
            elif out is None and not rest[i].startswith("-"):
                out = rest[i]
                i += 1
            else:
                out = None
                break
        if out is None:
            print("usage: audit-agent-guard.py [--scan OUT [--projects DIR]]", file=sys.stderr)
            return 2
        try:
            return scan(out, projects)
        except Exception as e:      # one line, exit 2: the caller treats a scan that did not run as a failure
            print("audit-agent-guard: the scan did not complete: %s: %s" % (type(e).__name__, e), file=sys.stderr)
            return 2
    print("usage: audit-agent-guard.py [--scan OUT [--projects DIR]]", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
