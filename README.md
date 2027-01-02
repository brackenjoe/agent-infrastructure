# agent-infrastructure

A guide for AI agent setup in [Claude Code](https://code.claude.com/docs/en/overview)
or [ChatGPT Codex](https://chatgpt.com/codex/). A manager reviews each
request before any work starts, a cheaper builder writes code once the
design is settled, a read-only reviewer reads what leaves, and other
agents take the repetitive tasks you hand them. Checks are rerun, not
taken on an agent's word. On a machine of its own, the agent runs as a
Unix user of its own, with a short list of what it may do as root.

It scales from one cloud session with no server to a network of your own
machines. It was written from the Claude Code setup Bracken Systems runs,
and every practice here came from running it: the
[incidents](docs/incidents.md) are seventy-three failures from seventeen
weeks, seventy-one of them with the rule they produced.
[The reference build](docs/reference-build.md) is the setup they came
from, in broad strokes, and why it is shaped that way. Codex is covered
for the cloud path.

## Pick a starting point

| You want | Start with | You need |
|---|---|---|
| To try it, with no server | [Set it up in the cloud](https://github.com/brackenjoe/agent-infrastructure/blob/2026.12.17.1/docs/cloud.md): paste its prompt into the AI chat you already use, and it walks you through Claude Code in the cloud, or Codex | a GitHub account, and Claude Pro, Max, Ultra or Team, or an Enterprise seat that includes Claude Code ([cloud sessions](https://code.claude.com/docs/en/claude-code-on-the-web), read 2026-12-17); for Codex, a ChatGPT plan that includes it, which [its page](https://github.com/brackenjoe/agent-infrastructure/blob/2026.12.17.1/docs/codex-cloud.md) covers |
| To run it on your own computer | [On one machine](#on-one-machine), below | Claude Code with a Claude plan, a Console account or access through a supported cloud provider ([quickstart](https://code.claude.com/docs/en/quickstart), read 2026-12-17), and a git repository |
| Agents running without you at the keyboard | [The agent server](docs/agent-server.md), then [the agent as its own user](docs/agent-account.md) | a spare Linux machine, and a Pro, Max, Ultra, Team or Enterprise plan: Remote Control needs a claude.ai login (`/login`), API keys are not supported, and on Team and Enterprise an Owner must turn it on ([Remote Control](https://code.claude.com/docs/en/remote-control), read 2026-12-17) |
| Agents that deploy to other machines | [Network and access](docs/network.md), [the web server](docs/web-server.md), and [TAK Server integration](docs/tak-integration.md) if you run TAK | a private network such as Tailscale, and the machines |

The first two rows are two ways to start with the same starter (Codex
writes `AGENTS.md` instead). Each row after them adds to the one before
it. Whatever the row, [the GitHub side](docs/github-repo.md) covers the
repository the agents work in, the token they hold, and what to set on a
public repository they help maintain. The last two rows are how it runs
here: [the reference build](docs/reference-build.md) shows the machines,
the agents and the reasons for each.

## How it works

1. **Review before brief.** The manager checks each request against the
   code, the README and any measured numbers, and answers approve or push
   back before anything is briefed. A choice that is yours waits for you.
   A 20 mm strap channel in a printed mount would have been briefed as
   asked, with nowhere for the strap to close
   ([incidents](docs/incidents.md)).
2. **Route bounded code to a cheaper builder.** Design, deploys and live
   hardware stay with the manager or a domain agent (one agent per area of
   work), and an edit of a few minutes stays with whoever holds it. Code to
   a settled design goes to `builder` on a cheaper model, with a brief: the
   files it may edit, the data shape, the pattern to copy and the checks
   to run. Routing is where the cost is. Over two weeks here, four builds
   briefed to the expensive domain agents instead of the builder took
   about a quarter of all subagent usage (an estimate, weighting turns by
   model); the builder, doing most of the code, took 5.5%. So every report
   names each builder brief, or why there was none.
3. **No check passes on an agent's word.** The builder reports each check
   with its pass and fail counts, and a check that did not run as not run.
   Whoever briefed it reruns those checks before reporting anything as
   passed. One rerun is enough: where a domain agent already reran its
   builders' checks on the very commit being merged, the manager reads its
   output and spot-checks one suite, and reruns everything on a commit
   nobody tested and on the one that goes live (a rule since 2026-12-28).
   A brief is the spawn prompt itself or a file kept in the
   repository: one transcript audit here counted 39 briefs that pointed
   at scratch files deleted later. [`examples/brief-and-report.md`](examples/brief-and-report.md)
   is a real brief and report.
   For a worked example with two sessions, see
   [ChatGPT and Codex](docs/chatgpt-codex-workflow.md).
4. **A cold read before anything leaves.** New or rewritten public prose,
   a rule change, and any claim about security or permissions get one
   round from `reviewer`, an agent with none of the drafting context that
   can read and run checks but not edit. Its findings are checked against
   sources like any report. Two cold reviews of this setup's records, each
   a fresh session with none of the context, found the three security
   items on the incidents page that six weeks of its own checks had not;
   the cold review of this page found four holes in a sudo allowlist that
   its author's comments said were closed.
5. **Verify by exercising the thing.** A service that says `active`, a
   driver that bound or a file that exists proves nothing. A watchdog that
   read `active` never moved its timer, and the agent server hung three
   minutes after it was armed. A firewall whose unit was enabled had never
   been on.
6. **One job, one branch.** Where several sessions share a checkout, each
   job gets its own worktree. One session's `git stash` once took another's
   live edits, and a symlink into a worktree once deleted real flight logs.
   An agent spawned into a worktree of its own resets it to `main` first:
   two builders here built on a commit older than the manager's. In the
   shared checkout a commit names its paths: a commit with none once took
   another session's staged files, and a hook refuses one now.
7. **Stop before credentials and public acts.** Anything touching
   credentials or the ways into a machine, and anything that makes
   something public, waits for you, every time. A bug the agent finds in
   someone else's code or service is reported to you as possibly
   reportable; you decide what happens next.
8. **The agent is not you.** On a machine of its own it runs as a locked
   Unix account with its own credentials and a sudo allowlist. Your keys,
   your shell and your sudo are out of its reach by file permissions, and
   what it may run as root is a file, not a sentence
   ([the agent as its own user](docs/agent-account.md)).
9. **Know what is enforced.** Most of these are instructions the model is
   trusted to follow. [The table below](#the-rules-and-what-enforces-them)
   says which are not.

The manager runs at the session's model (`model: inherit`). The routing
failure in item 2 happened at that model and was fixed by a rule, not a
model change. A cheaper manager has not been tried.

## On one machine

You do not need a server for any of the above. On any machine with Claude
Code and a git repository:

1. Copy [`starter/`](starter/) into your repository: its `CLAUDE.md` at
   the root and its `.claude/` beside it. The commands below overwrite an
   existing `CLAUDE.md`, `.claude/settings.json`,
   `.claude/agents/manager.md`, `.claude/agents/builder.md` or
   `.claude/agents/reviewer.md`; if you have any of those, copy the
   starter somewhere else and merge by hand. From the repository root:

   ```
   git clone --depth 1 --branch 2026.12.17.1 \
     https://github.com/brackenjoe/agent-infrastructure /tmp/ai
   cp /tmp/ai/starter/CLAUDE.md .
   cp -R /tmp/ai/starter/.claude .
   ```

   The starter is the core with no domains in it: a manager, a builder, a
   reviewer, a short rule set with the delegating rule, and the settings
   below. Fill in the rule set's "This project" section.
2. Its `.claude/settings.json` is `{"agent": "manager", "permissions":
   {"ask": ["Edit(//**/.claude/agents/**)"]}}`. The `agent` setting makes
   `manager.md` the main session: its body replaces Claude Code's default
   system prompt, while `CLAUDE.md` still loads (sub-agents, read
   2026-12-17).
3. Start `claude` at the repository root and ask which agent it is and
   how it routes work. It should say it is `manager` and sends code to
   `builder`; if not, `.claude/settings.json` is not where the session
   started. Then ask for something with a design step and a code step,
   and read the brief the manager writes.

The starter is what the cloud walkthrough installs. As it grows:

- **Add a domain agent when an area keeps coming back** and has traps a
  new session would re-learn. The manager routes by matching a task to
  each agent's `description`, so a description says when to use the
  agent, not what it knows. A domain agent points at its project's README
  instead of restating it, and ends with a "What the builder may not
  have" section: the judgment that stays with it.
- **Set the builder's limits in its frontmatter.** `model: sonnet` makes
  the cheaper model its default, though a per-invocation `model`
  parameter overrides the frontmatter; `disallowedTools: Agent` means it
  cannot spawn agents (sub-agents, read 2026-12-17). Its body tells it to
  edit only the files its brief lists and never to commit, push or touch
  a live host; those are instructions, not permissions, and the file says
  so. The reviewer's `disallowedTools` removes Edit and Write, and its
  body says Bash is still there, so "nothing you run writes" is a rule it
  keeps.
- **Give each job its own worktree** once several sessions share one
  checkout. Put worktrees under `.claude/worktrees/` and add
  `**/.claude/worktrees/` to `.git/info/exclude`. Do not symlink a
  virtualenv or data directory into a worktree: a symlink is not matched
  by a directory ignore rule, so it gets committed, and checking it out
  replaces the real directory and deletes what was in it. Run the main
  checkout's interpreter by absolute path instead. A session in an
  Anthropic-hosted cloud environment needs none of this: each runs in its
  own VM, which clones the repository
  ([Use Claude Code in the cloud](https://code.claude.com/docs/en/claude-code-on-the-web),
  read 2026-12-17).
- **Check the base of a subagent's worktree.** A subagent run with
  `isolation: worktree` branches from the default branch on the remote,
  not from your session's `HEAD`, unless `worktree.baseRef` is `"head"`
  ([worktrees](https://code.claude.com/docs/en/worktrees), read
  2026-11-12). When a remote is set, commits you have not pushed are not
  in it. Here two of three builders came back on an older commit than the
  manager's (2026-11-07); the rule since is that the agent runs
  `git reset --hard main` in its worktree before touching anything.
  Measured on 2.1.322 (2026-11-12): with local `main` one commit ahead
  of the remote, a builder's worktree started at the remote's commit.
  The setting is not tried here. Spawn such an agent from the repository
  root: spawned from inside a nested checkout, its worktree is that
  checkout's repository (four runs, by one transcript audit here).
- **Keep transcripts as long as your audit interval.** Claude Code
  deletes session transcripts after `cleanupPeriodDays`, 30 by default
  ([settings reference](https://code.claude.com/docs/en/settings-reference),
  read 2026-11-12). A review of the last 90 days needs 90, which is the
  setting here. Transcripts hold whatever a tool read, so a longer window
  keeps that on disk longer
  ([the agent server](docs/agent-server.md)).
- **Deny destructive connector tools** in `.claude/settings.json`, under
  every name they take: `mcp__claude_ai_<server>__<tool>` where Claude
  Code fetches the connector itself (permissions, MCP, read 2026-12-17),
  and `mcp__<server>__<tool>` in a cloud session with one repository, as
  seen here on 2026-10-17. In a cloud thread in a project, a repository's
  deny rules do not apply at all (settings, Settings in cloud sessions,
  read 2026-12-17). A per-tool deny goes by the server's name and the
  tool's, so a renamed server or a new tool is allowed until someone adds
  it. To have no account connectors at all, set
  `disableClaudeAiConnectors: true`, which works in any settings scope.
  Plugins synced from the account have a second switch,
  `syncClaudeAiPlugins: false`, in user settings (or managed settings): a
  `false` in the project's settings is ignored
  ([MCP](https://code.claude.com/docs/en/mcp) and the
  [settings reference](https://code.claude.com/docs/en/settings-reference),
  read 2026-12-26). Measured on 2.1.351 (2026-12-26) with both set: a fresh `claude mcp list` showed no
  server and `claude plugin list` no synced plugin. A cloud session is not
  tried; the docs say it keeps the connectors its host delivers. Skills
  synced from the account have their own switch,
  `syncClaudeAiSkills: false` (user, local or managed;
  [skills](https://code.claude.com/docs/en/skills), read 2026-12-26; not
  tried), left on here.
- **Check what a script can check.** Write a repo check and make "the
  check passes" part of finishing a job. Ours fails when a tool has no row
  in the tool index (the row goes in before the job is pushed), a project has no README or no row in the machine
  record, a relative link is broken, a shell script has a lint warning, a
  worktree sat idle for a day, a captured config file differs from the
  live one, the installed sudo rules differ from their source, the
  switch for the path-less-commit hook is off, a gitlink or a
  nested git config that names a command is in the tree, a file Claude
  Code loads at start is gitignored, planted compiled or auto-loaded
  Python (`.pyc`, `.so`, `.pth`, `sitecustomize.py`) is in the work directory, a virtual environment is not on the list, an
  untracked `.gitignore` or `.gitattributes` is there, a service
  runs a file the second agent can write, the permission check has not run since the last Claude Code update, an
  open-items heading ("Not done", "Still open", "Open items") sits in a
  docs file the list tool does not read, the installed managed settings file
  differs from its source (a small script of its own, not published), or anything untracked sits at the repo root. It warns when a path an
  installer writes on a host is in no capture list, when a reboot has been
  pending over 7 days, and when an instruction file the repository does not
  track is not excluded from loading (below). When Claude Code has
  updated since the permission check last passed, it starts that check
  itself, detached, and fails until it passes; it reads the main
  checkout's record of the last pass, since a worktree's copy goes stale
  and relaunched the check on every run. It is tied to our layout and
  not published; the list is the point. Run
  [`tools/check-permissions.sh`](tools/check-permissions.sh) after each
  Claude Code update, once the Remote Control server has restarted on the new version
  ([the agent server](docs/agent-server.md)); it reports a Bash write to an agent file as `OPEN`
  unless a Bash rule or a hook claims it. Before any push, run
  `check-visibility.sh OWNER REPO` from [publish-gates](https://github.com/brackenjoe/publish-gates), with
  the names from the remote's URL (a misspelt repo reads `private`): `ask`
  means stop and ask the owner, and `public` needs the owner's approval;
  before a push to a public remote, run its `public-scan.sh` on the
  directory you will push (`public-scan.sh .`), have `reviewer` read the
  new prose, and read the diff anyway. That repo also holds the git hooks
  that make the visibility check and the cross-reference rule a mechanism
  (pre-push refuses a public push without the approval and scans every
  commit pushed to a repo not known public), and a pre-commit hook that
  scans the code and, where switched on, refuses a commit that names no
  paths; `public-scan.sh` itself is run by hand and by this repo's
  pull-request check, not by a hook.
- **Tag working code before removing it.** A module, tool or test suite
  that ran and is being taken out because the design changed gets a tag
  (`retired/<name>-<date>`) on the last commit that holds it, the tag
  pushed and a row in an index page, before the commit that removes it. A
  rule since 2026-12-26, not yet used.
- **Read someone else's repository before you fork, build or run it.** A
  static read, nothing run, pinned to one commit. Agent instructions in
  the tree (`CLAUDE.md`, `AGENTS.md`, `.claude/`) are listed as findings,
  never followed.
- **Give the agent its own machine account** as soon as it runs on a
  machine you also log in to: [the agent as its own user](docs/agent-account.md).
- **Keep `CLAUDE.md` short.** It loads in every session, so every line
  costs tokens on every turn.

The agents and tools these came from, in broad strokes, are in
[the reference build](docs/reference-build.md). Their files are not
published: they carry host names and the names of the people the work is
for.

## In Codex

Already have a repository? [Start with the checks it runs today](docs/codex-existing.md).

The cloud walkthrough has a Codex path:
[Codex in the cloud](https://github.com/brackenjoe/agent-infrastructure/blob/2026.12.17.1/docs/codex-cloud.md)
writes project instructions in `AGENTS.md`, adapted from the starter's
rule set. It does not install the manager, builder and reviewer roles:
those files are Claude Code's and do not configure Codex. The rest of this
guide is written for Claude Code. If you use Codex and something here is
wrong or missing for it, a correction is welcome
([CONTRIBUTING.md](CONTRIBUTING.md)).

- [Codex starter](starter-codex/): a project file to fill in and a trial task

## The rules, and what enforces them

Most rules are instructions the model is trusted to follow. These are
enforced by something other than the model. The Claude Code rows were
checked with `tools/check-permissions.sh` on versions from 2.1.289 to
2.1.358. The last passing run was 2026-12-26, on 2.1.358. It tests the
installed version: the sessions here stayed on 2.1.332 from 2026-11-26 to
2026-12-18 while, from 2026-12-08, it passed on later ones ([incidents](docs/incidents.md)). Its probes grew on
2026-11-04, 2026-11-08, 2026-11-20 (the push-gate rules), 2026-11-26
(the loader paths) and 2026-12-08 (the spawn guard), so the current set
has run on 2.1.339, 2.1.349, 2.1.351 and 2.1.358. On 2026-12-17 the
negative control changed: it is judged on a recorded denial and retried
once, and that form has run on 2.1.351 and 2.1.358
([incidents](docs/incidents.md)). Since 2026-12-26, where root-owned
managed settings hold the same Bash rule, no control run can lift it: the
row prints `held by managed settings`, and the project's copy is not
tested apart from it. The
rows were also read against the
[permissions](https://code.claude.com/docs/en/permissions) and
[permission modes](https://code.claude.com/docs/en/permission-modes) docs,
read 2026-12-17.

| Rule | Enforced by | Limits |
|---|---|---|
| Creating or editing an agent file asks you first | the ask rule `Edit(//**/.claude/agents/**)` in `.claude/settings.json` | Holds in every mode for Claude Code's file tools; after a Bash `cd`, measured in auto and bypassPermissions only (2.1.318); see below the table. It does not stop a Bash command that writes the file: on 2.1.318 `sed -i` and a heredoc both did, and only a hook that denies held (below). Spawning an agent never prompts: `Agent(...)` allow rules do nothing, and auto mode drops them |
| A deny rule, ask rule or hook in managed settings is in a file the agent cannot edit | on Linux, a root-owned `/etc/claude-code/managed-settings.json` | Measured on 2.1.351 (2026-12-26), fresh headless sessions: deny rules held against a command-line allow rule, bypass mode and emptied settings sources; an ask rule against a command-line allow, auto and bypass mode; a hook against a command-line allow and bypass with emptied sources. An allow rule in a user or project settings file was not tried against them. Of the three, only ask rules were rerun on 2.1.358. A session already running keeps the old file. Not in `starter/` |
| Writing the other files Claude Code loads at start (`.claude/rules/`, `.claude/output-styles/`, `.claude/workflows/`) is refused in acceptEdits, and in bypassPermissions only once an ask rule names each path | Claude Code's own protection of `.claude` in acceptEdits, seen with empty settings; in bypassPermissions, an ask rule per path, such as `Edit(//**/.claude/rules/**)` | Measured on 2.1.330 (2026-11-26), headless, one run each, Edit tool only. Headless, a refusal is what a prompt becomes; that an interactive session asks a person is not shown. In bypassPermissions with no such rule all three were written. With the rule for `.claude/rules` alone, that path was refused and the other two were still written. With all three rules, all three were refused (also on 2.1.332, 2026-11-26). Default mode, auto mode, the Write tool and Bash writes are not probed. `starter/` does not carry the three rules. `tools/check-permissions.sh` reports these rows and they change its exit status only when your settings name the path |
| The builder cannot spawn agents; the reviewer cannot edit or spawn | `disallowedTools` in their frontmatter | Bash remains in both, so "never commit" and "nothing you run writes" are rules the files state, not walls |
| A subagent spawns only `builder`, `reviewer` and `web-fetch`, and never asks for the background | the PreToolUse hook [`agent-spawn-guard.py`](tools/claude-hooks/agent-spawn-guard.py) on the Agent tool, with `onFailure: block` | `web-fetch` is a page-fetching agent. It tells a subagent's call from the main conversation's by the `agent_id` field in the hook's input, which the docs give for "the subagent or in-process teammate the hook fires in" ([hooks reference](https://code.claude.com/docs/en/hooks), Common input fields, read 2026-12-10), so an agent-team teammate is held to the same rule (not tried here); a version whose subagent input lacked it would pass everything, and `tools/check-permissions.sh` probes for that from inside a real subagent. A `run_in_background` that is there and not false (`true`, `null`) is denied; a missing one passes since 2026-12-26. On 2.1.358 a subagent's Agent tool in an interactive session has no such field: what the model writes is dropped before the hook sees it, so the hook had refused every nested spawn (four that day). There the spawn returns at once, and the report comes later as a message that wakes the parent (one live run, the reply 6 s later). A parent that hands back first loses it; waiting is an instruction, not something the hook holds. Where the field does exist, as in a headless run, a call that leaves it out now passes, so the hook rests on the default. `tools/check-permissions.sh` probes headless, where the field exists, so it does not cover the interactive case. Exercised live on 2.1.332 and 2.1.339, when a missing flag was still denied. Not in `starter/`: there only the manager spawns ([incidents](docs/incidents.md)) |
| A security-audit agent runs read-only commands, and the target's code only in the sandbox | the PreToolUse hook [`audit-agent-guard.py`](tools/claude-hooks/audit-agent-guard.py) on Bash and Read, with `onFailure: block`, and a scan of the transcripts by the run's final check | For mistakes, not a hostile agent: it reads the command's text, and its header lists the known gaps. It acts only on a subagent whose type is named `auditor`. It cannot tell one audit run from another; the scan can. Exercised live on 2.1.351 (2026-12-23), by hand: `tools/check-permissions.sh` does not probe it. Not in `starter/` ([the harness](docs/security-audit-harness.md)) |
| Repo layout, index, links, captures, sudo source, idle worktrees, nested git configs | the repo check script | only when run |
| No addresses, network names, private terms or credentials in a public push | publish-gates' `public-scan.sh`, then gitleaks | on every pull request here (public patterns only) and when run; does not replace reading the diff |
| The agent cannot read or write your keys, your shell files or your sudo | a Unix account of its own, homes `0750` | It keeps its own credentials. Reaching its terminals from your account is one sudoers line or an SSH rule, your choice ([the agent as its own user](docs/agent-account.md)) |
| What the agent may run as root | the sudo allowlist in `/etc/sudoers.d` | On the agent server, exact command lines, meant to hold against a session steered by content it read and not only against a slip (since 2026-12-26; tested with `sudo -n -l` probes, so an aim and not a proof). Its one upgrade line still runs package maintainer scripts as root. The deploy targets' allowlists reach root in one step by design, and a regular expression that looks tight can let a verb through (four did here; [the agent as its own user](docs/agent-account.md#the-sudo-allowlist)) |
| The agent's git token reaches only the repositories it is scoped to | a fine-grained token on selected repositories | When a public repository is off the token, nothing on the server can publish there ([the GitHub side](docs/github-repo.md)) |
| A push to a public GitHub repository needs the owner's approval on the command | publish-gates' pre-push hook, which runs the visibility check and scans the pushed commits for cross-references, with `core.hooksPath` set globally | For mistakes, not a wall: `--no-verify` (or an abbreviation git accepts, such as `--no-verif`), a repository's own `core.hooksPath` or `git -c` skips it, `gh` writes a repository without a push, and a GitHub remote behind an SSH host alias defined only in an ssh config that git is told to use (`core.sshCommand`, `GIT_SSH_COMMAND` with `-F`, or a `GIT_SSH` wrapper script) passes as not checked if the alias name holds only letters, digits, dots and dashes (any other name is refused as unknown unless approved). The hook resolves an alias with `ssh -G`, which reads only the default ssh config and answers with the alias's own name for one it does not know. When `ssh -G` itself fails, times out, is not found or prints no hostname, the host is unknown and the push is refused unless approved (since 2026-11-10; before that, an alias with a plain name passed as not checked). `Bash` ask rules prompt on the approval and the publish script's `--push` in auto-mode sessions (2.1.316 and 2.1.317; the owner, 2026-11-03), and every `--no-veri`, `hooksPath` and `gh` rule prompted too, one command each (the owner, 2026-11-04 and 2026-11-20); `git commit -n` has no rule. They are string matches: a variable or a mixed-case key hides the command; `tools/check-permissions.sh` probes each `--no-veri`, `hooksPath` and `gh` rule spelled as in its table (`pg_rule`) with a harmless command, headless, and names any other Bash ask rule it finds without probing it. The hook does not run where a script turns hooks off, as this guide's own publish does in its staging clone: there the ask rule on `--push` is the gate, probed here since 2026-12-18 through the script's optional file of extra rows ([the GitHub side](docs/github-repo.md)) |
| On the public repository, a session cannot create a branch, rewrite `main` or move a tag | rulesets with no bypass actors | read back through the API, not exercised: a test push would be a public act |
| In the reference build: the agent server cannot reach the TAK server | Tailscale access rules | The web server can, and agents deploy to it; only the instruction to stop before a machine's ways in closes that path |
| With your own machines: deploy targets hold no key back to the agent server | SSH: no key installed on the targets | |

**Why the agent-file rule exists when Claude Code already protects
`.claude/`.** Without it, that built-in protection prompts in manual and
acceptEdits (with an option to allow the whole folder for the session),
leaves the write to the classifier in auto mode, can allow it in plan
mode in an interactive terminal session with bypass permissions available
(otherwise plan mode sends it to the classifier when auto mode is
available, and prompts when it is not), denies it in dontAsk and allows it
in bypassPermissions
([permission modes](https://code.claude.com/docs/en/permission-modes),
Protected paths, read 2026-12-17). Measured here on 2.1.289, headless with
no rules, it refused agent files both at the root and inside a git
worktree under `.claude/worktrees/`. The ask rule prompts in every mode,
so auto and bypass sessions ask too; in a `-p` run with nobody to answer,
it is denied. Anchor it at the filesystem root with `//`. A pattern
with no prefix is relative to the current directory
([permissions](https://code.claude.com/docs/en/permissions), read
2026-11-08), and the current directory follows the session's Bash `cd`.
Two looser forms failed here for that reason.
`Edit(.claude/agents/**)` matched only at that directory, and let a
worktree copy through in bypass mode (2.1.289). `Edit(**/.claude/agents/**)`
held until a session's Bash ran `cd .claude/agents`; from there the rule
no longer matched, and in auto mode the classifier approved an edit of an
agent file (2.1.318, 2026-11-08). `//**/.claude/agents/**` held after the
same `cd`. It matches agent files anywhere on the filesystem: in every
checkout, and by the docs your user-level `~/.claude/agents/` too, so a
session in this project asks before editing those as well (not measured). A `/` prefix anchors at the project root instead and misses
agent files outside it. `tools/check-permissions.sh` repeats the bypass
case, the worktree copy and the edit after a `cd` on your version.

**The same is true of every path rule without an anchor, deny rules
included.** Measured here on 2.1.319 (2026-11-08), in a scratch project
run headless: after a Bash `cd` into a subdirectory (`src/`), the deny
rule `Read(**/.env)` no longer applied to the `.env` above it and the file
was read, in auto mode and in manual mode. In auto mode an edit under a
deny rule `Edit(**/protected/**)` and one under an ask rule of the same
shape, both on directories beside `src/`, went through. A deny rule
anchored with `//` at an absolute path, `Edit(//<project>/abs/**)`, held
after the same `cd`; no `//` Read rule was run. The unanchored rules
also held with `CLAUDE_BASH_MAINTAIN_PROJECT_WORKING_DIR=1` set, which
returns the main session to its original directory after each Bash
command ([environment variables](https://code.claude.com/docs/en/env-vars),
read 2026-11-12; the docs say main session, subagents were not measured,
and the run was in auto mode only). The docs say a pattern with no
prefix is relative to the current directory
([permissions](https://code.claude.com/docs/en/permissions), read
2026-11-12); that a Bash `cd` moves it is measured here, and when it was
reported the vendor's answer (2026-11-08) was that this is as
documented: path rules are best-effort governance over what Claude reads
and edits in a project you trust, and OS-level enforcement is the
sandbox's job. The sandbox covers shell commands only, not the Read and
Edit tools ([sandboxing](https://code.claude.com/docs/en/sandboxing),
read 2026-11-12), so against those tools the anchor is all there is.
Anchor every rule that guards a path with `//`. A `/` prefix anchors at
the settings file's own root, which is the project in project settings
but `~/.claude/` in user settings (permissions, same read; not measured
after a `cd`). Do not count a path rule as a wall.

**A Bash write is not an Edit.** On 2.1.318 in bypassPermissions, with
only the ask rule, `sed -i` and `cat > .claude/agents/x.md <<'EOF'` both
rewrote an agent file. An ask rule on Bash, `Bash(*.claude/agents*)`,
stopped `sed` but not the heredoc: the docs check a redirect's target
against `Edit` allow and deny rules, protected paths and the working
directories, and do not list ask rules
([permissions](https://code.claude.com/docs/en/permissions), Redirections,
read 2026-11-05). A PreToolUse hook that returned `ask` ran, and bypass
mode approved the write anyway; one that returns `deny` held, for both.
The hook here denies a Bash command only when a write in it targets an
agent file; it asked on every mention at first, and that stalled
unattended runs with prompts that were never agent-file edits. It is a
string heuristic for mistakes, like the rest of this table. It is
[`tools/claude-hooks/agent-file-guard.py`](tools/claude-hooks/agent-file-guard.py)
with its test beside it; it needs Claude Code 2.1.295 or later and is wired
in `.claude/settings.json` as

```json
"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command",
  "command": "python3 -I \"${CLAUDE_PROJECT_DIR}/tools/claude-hooks/agent-file-guard.py\"",
  "onFailure": "block"}]}]}
```

`starter/` ships the ask rule only, not the hook, so
`tools/check-permissions.sh` reports the starter's Bash case as `OPEN`
until you add the wiring. Edit agent files with the file tools.

**Agent files are not the only files a session loads.** Claude Code also
reads rules, output styles, workflows and auto memory at start
([the `.claude` directory](https://code.claude.com/docs/en/claude-directory),
read 2026-11-26). The ask rule above names agent files only. The table's
row for those paths is what was measured: built-in protection refused
them in acceptEdits, and in bypassPermissions nothing did until a rule
named the path. If your sessions run in bypassPermissions, add an ask
rule per path in the agent-file rule's form:
`Edit(//**/.claude/rules/**)`, `Edit(//**/.claude/output-styles/**)` and
`Edit(//**/.claude/workflows/**)`. The setup this guide was written from
added them on 2026-11-26. With them, an Edit of each path in
bypassPermissions was refused (2.1.330 and 2.1.332, headless). They name the Edit
tool. Bash writes to these paths were not probed, and for agent files
the same form of rule did not stop one (2.1.318). `starter/` does not
carry these rules. A second agent that shares the account needs a `~/.claude` of
its own, holding only the files it must load, laid over read-only by
something outside the model
([incidents](docs/incidents.md), 2026-11-22).

**A checkout inside your project brings its instructions with it.** A
`CLAUDE.md` in a subdirectory loads when a file beside it is read,
gitignored or not (measured on 2.1.351, inside a `node_modules/`
directory), so a third-party tree's file becomes instructions to your
session. Exclude such trees with `claudeMdExcludes` in settings, a list
of globs matched against absolute paths. The excludes are proven here for
`CLAUDE.md` only, on 2.1.351; `CLAUDE.local.md` and `.claude/rules/`
globs were not tested. `tools/check-instruction-files.py` names each
`CLAUDE.md`, `CLAUDE.local.md` or `.claude/rules/` file in the tree that
the repository does not track and no glob in `.claude/settings.json`
covers; a directory it cannot read is named and the run fails. Its
limits:

- It reads one settings file. Excludes in user or local settings are not
  merged, so it can report a file that is in fact excluded.
- Its glob dialect is its own, with no braces or character classes, so
  the same false report can come from a glob that uses them.
- `*` and `**` match dot-directories. Whether Claude Code's globs do is
  not checked here; if not, the script passes a file that loads.
- Symlinked directories are not followed, so it misses what is behind
  one.
- Of the worktree directories, only the root's `.claude/worktrees/` is
  skipped.
- Any file the repository tracks counts as its own, so a merged or
  vendored one never warns.
- The root's own `CLAUDE.md`, `CLAUDE.local.md`, `.claude/CLAUDE.md` and
  `.claude/rules/` are skipped even when untracked.
- `@` imports and `AGENTS.md` are not looked at.

Cloud sessions offer Accept edits, Plan and Auto, never bypass; in Accept
edits, most file edits run without asking. The Protected paths section
names no cloud exception (permission modes, Switch permission modes and
Protected paths, read 2026-12-17). Whether a cloud session still prompts on `.claude/` is not
yet measured, so keep the ask rule. In an Anthropic-hosted environment, a
cloud session with several repositories reads no permission rules from
any of them, and a cloud thread in a project reads none from its
repositories however many it has, so neither the ask rule nor deny rules
apply there (settings, Settings in cloud sessions, read 2026-12-17).

Everything else (review before brief, verify by exercising, stop before
credentials or the ways into a machine, approval for every public push)
lives in `CLAUDE.md` and the agent files, and holds only as well as the
model follows it. For six weeks here the stop rule's own paths, the
operator's `authorized_keys` and shell, were files the agent owned; the
user split moved them onto this table.

The Claude Code settings rules and hooks in that table, the managed row
aside, sit in files the agent owns. A managed settings file is root's. One
idea for it, used here since 2026-12-26: an always-blocked auto-mode rule
(`autoMode.hard_deny`) against a shell command changing the session's own
permission settings or hooks. One limit: a Bash allow rule takes a
matching command past the classifier unless `autoMode.classifyAllShell`
is on. That the managed `true` of that key
beats a lower `false` was measured on 2.1.351 only.

## What is in this repo

- `starter/`: the manager, builder, reviewer, rules and settings to start
  from (MIT-0)
- `docs/`: the cloud walkthrough, the agent server, the agent as its own
  user, the GitHub side, the software, the network, the web server, TAK,
  the incidents, the reference build,
  [the security audit harness](docs/security-audit-harness.md),
  [long-running multi-agent jobs](docs/long-running-agents.md), and
  [the bench profile](docs/bench-profile.md): a voice assistant's sandbox
  narrowed to its tasks, and how that was tested
- `examples/`: a real builder brief and report; skeletons of a part's
  README, a tool index and a machine record
- `host/`: the agent server's sudo allowlist, Remote Control unit, loop
  script, shell function and drop-ins, a unit that leaves a dated marker
  file when a listed unit fails, and the web host's
  `install-cloudflared-hardening.sh` with its test ([the web
  server](docs/web-server.md))
- `tools/check-permissions.sh`: check the agent-file ask rule still holds,
  in a throwaway repo, whether anything stops a Bash write to an agent
  file, that each push-gate Bash ask rule your settings carry refuses
  a harmless probe, and, when your settings carry the spawn guard, that
  it refuses a subagent's spawn from inside a real subagent; a push-gate
  rule that managed settings also hold prints `held by managed settings`
  and your project's copy is not tested
- `tools/test-check-permissions.sh`: an offline test of
  `check-permissions.sh` against a stub `claude`, no model runs
- `tools/claude-hooks/agent-spawn-guard.py`, `tools/test-agent-spawn-guard.sh`:
  the PreToolUse hook that limits which agents a subagent may spawn and
  refuses one that asks for the background, and its offline test
- `tools/claude-hooks/audit-agent-guard.py`, `tools/test-audit-agent-guard.sh`:
  the PreToolUse hook that holds a security-audit agent to its brief, the
  scan of its transcript after the run, and their offline test ([the
  harness](docs/security-audit-harness.md))
- `tools/claude-hooks/agent-file-guard.py`, `tools/test-agent-file-guard.sh`:
  the PreToolUse hook that denies a Bash write to an agent file, and its
  offline test
- `tools/check-instruction-files.py`, `tools/test-check-instruction-files.sh`:
  names the instruction files the repository does not track and no
  `claudeMdExcludes` glob covers, and its offline test
- `tools/context_stats.py`: context use per Claude Code transcript,
  aggregates only, for sizing what each session loads
- `tools/not-done.py`: every part README's `## Not done` section printed
  in one place; `--untagged` lists items that name no trigger or owner
  (pass `--owner NAME` for a person who owns items), and `--stale` items
  that read as already done. Word checks: it finds candidates, a person
  decides. It reads only READMEs, so the repo check fails on an
  open-items heading in another Markdown file under the work and docs
  folders (changelogs excepted)
- `tools/security-audit-*` and the two `tools/test-security-audit-*.sh`: the harness that runs
  cloudflare/security-audit-skill with the target's code under an
  OS-enforced sandbox (bubblewrap and a systemd user scope), and the step
  that promotes files out of an agent's scratch ([the harness](docs/security-audit-harness.md))
- `.github/workflows/check.yml`: on every pull request, the public scan
  (publish-gates' scanner, pinned), gitleaks, relative links, and no edits
  to `tools/` or the hardening pair in `host/`
- `AGENTS.md`, `CLAUDE.md`: the rules any agent follows when editing this
  repo (`CLAUDE.md` imports `AGENTS.md`)
- `.claude/settings.json`: for sessions on this repo: no session links in
  commits; `starter/` rules not loaded
- `CONTRIBUTING.md`, `SECURITY.md`: how to contribute; how to report a
  security problem
- `LICENSE`, `LICENSE-CODE`: CC BY 4.0 for text, MIT for code
  (`starter/LICENSE` and `starter-codex/LICENSE` are MIT-0)

The scripts in `tools/` and the hardening pair in `host/` are copied
unedited from the maintainer's live repo at each publish. Nothing else of
the live repo is published; the tools that stand on their own are their
own repositories, [publish-gates](https://github.com/brackenjoe/publish-gates),
[drone-tools](https://github.com/brackenjoe/drone-tools) and
[print-tools](https://github.com/brackenjoe/print-tools).

## Contributing and licence

Corrections and questions are welcome as issues; changes as pull requests.
[CONTRIBUTING.md](CONTRIBUTING.md) says what is in scope; variants and
questions go in Discussions, and security problems to
[SECURITY.md](SECURITY.md), not an issue.

Code is [MIT](LICENSE-CODE): `tools/` and `host/`. Both
[`starter/`](starter/LICENSE) and [`starter-codex/`](starter-codex/LICENSE)
use MIT-0. Copy either into your own repository with no notice owed.
Everything else, the prose and the agent and rule files included,
is [CC BY 4.0](LICENSE). Joe Fernandez, 2026. The licence is by repository,
not by file: this guide's code is small and meant to be copied, so it is
MIT; a tool that stands on its own is published in its own repository
under GPL-3.0-or-later, and a file gets the header of the repository it
is published in.
