# The security-audit harness

The `security-audit-*` scripts, the hook `audit-agent-guard.py` and their
four tests in [`tools/`](../tools/) are the harness the
[reference build](reference-build.md#under-evaluation) uses to run
[cloudflare/security-audit-skill](https://github.com/cloudflare/security-audit-skill)
(MIT) with its target's code under an OS-enforced sandbox. They are copied
unedited from the maintainer's live repo at each publish and are a
reference implementation: the sandbox, with `security-audit-seccomp.py` beside it, and the promote
tool stand on their own; the run, briefs and finish scripts assume the live repo's layout and
are there to read and adapt.

Tested on Ubuntu 24.04 (kernel 6.8) with bubblewrap 0.9.0, systemd 255 and
Python 3.12.

## What is here

| File | What it does |
|---|---|
| `security-audit-sandbox.sh` | Runs one command under bubblewrap inside a `systemd-run --user --scope`: no network but an isolated `lo`, a seccomp filter, a session keyring of its own, a cleared environment, the target, an optional venv and the agent's scratch directory read-only, the host's `/usr` and a short list of `/etc` files read-only, one size-capped tmpfs as the only writable place, not kept. The scope caps memory (no swap), CPU, tasks and wall clock; `prlimit` caps file size; stdout and stderr are each capped. `selfcheck` runs each of 36 controls: the containment ones with an attempt that must be refused, the rest (start, exit status, loopback, environment with a canary that must be absent) with a run that must succeed, and an unrunnable command must exit 125. |
| `security-audit-seccomp.py` | The seccomp filter and the small program the sandbox starts bubblewrap through (since 2026-12-30). It joins a new session keyring, sets the core-file limit so that a piped crash handler is skipped, writes the filter to a memory file and hands bubblewrap its descriptor. If any step fails, nothing runs (exit 125). Standard library only; x86_64 only. What the filter denies is stated exactly in its header. Not run by hand. |
| `test-security-audit-seccomp.py` | Offline test of the filter and the shim: the verdict for every rule, the system call numbers against the kernel's header, the fail-closed cases. Where the bench jail's own filter is present it also fails on a difference between the two that nobody decided; elsewhere that part is skipped. |
| `security-audit-promote.py` | Copies a file from an agent's scratch to its kept `artifacts/`: retained directory descriptors, no-follow walks, `fstat` before and after, exclusive creation; refuses symlinks, hard links, FIFOs, sockets, devices, changing or oversized files, any name that is not on the run's list, and always the names Claude Code, git or Python act on, such as `CLAUDE.md`, `.gitignore` and `conftest.py`. Standard library only. `selfcheck` plants each refused kind it can make without root and checks the device case against `/dev/null`. It is the promotion step the briefs name; nothing stops an agent with a shell copying into `artifacts/` another way. |
| `security-audit-run.sh` | The mechanical half of a run: set up a detached worktree and output directory, install the skill for the run, validate and check the output, land the reports, tear down. `check` and `land` refuse an artifact whose name is not on the run's list. `check` takes 40-hex and 64-hex commit ids, so a SHA-256 target repository works. |
| `test-security-audit-run.sh` | Offline test of the run script against a throwaway fixture repo. Needs the skill (below), the guard, git, jq, node and python3. |
| `security-audit-briefs.py` | Builds each agent's brief from the skill's method files and the run's metadata. In a sandboxed run every verifier brief requires a control: the harness run once more on a case that must not show the defect. The verifier records it in an evidence entry that starts `control:`. If the control shows it too, the verdict is at most `needs_validation`. The `sweep` role, run after `security-audit-finish.py findings`, writes one brief per confirmed finding, asking for other sites with the same root cause. `consolidate` does not read a sweep's result: the parent adds its candidates to `candidates.json` by hand. An optional `OUT/precedents.md`, the owner's settled rulings for the target (at most 8 KiB), is quoted as data in hunter, verifier, critic and sweep briefs. |
| `security-audit-finish.py` | The parent's finishing steps: agent results, the consolidation of the hunters' results into the coverage ledger and `candidates.json` (once per run; it refuses a ledger already consolidated), `findings.json`, the derived reports. Its `evidence` step, run after the artifacts are promoted and before the verdicts are read, writes nothing. It flags a `confirmed` verdict that has no sandbox or no promoted artifact behind it, that hedges ("should", "probably") with no captured output or artifact cited, or, on a sandboxed run, has no `control:` line. It exits 3 when it flags one. It checks text, not what ran. |
| `test-security-audit-finish.sh` | Offline test of the finish script, mostly its `consolidate` step, in a temp directory. Needs python3 only. |
| [`claude-hooks/audit-agent-guard.py`](../tools/claude-hooks/audit-agent-guard.py) | Holds audit agents to their brief: read-only commands, reads in an audit run's target and output, writes under an agent's `scratch/`, the target's code only through the sandbox. A Claude Code PreToolUse hook ([wiring](#the-guard)). With `--scan OUT` it judges a finished run's transcripts by the same rules, and there also holds each agent to its own run and its own scratch; `security-audit-run.sh check` calls that and fails without it. Python 3 standard library only. |
| `test-audit-agent-guard.sh` | Offline test of the guard: the hook's decisions and the transcript scan. |

## Threat model

The sandbox is for code you are auditing: a hostile upstream tree, run by
an agent to confirm a finding. It stops that code reaching the network,
reading the host's files other than the target, venv and scratch, `/usr`
and the listed `/etc` files (`passwd`, `group`, `hosts`, the loader cache
and a few more; the list is `ETC_FILES` in the script), and writing
anywhere but its tmpfs.

It refuses the operator's own mistakes, among them: a target, scratch or
venv that is `/`, is or contains the home directory, or is, contains or
sits under a credential directory (`~/.ssh`, `~/.gnupg`, `~/.aws` and the
rest of the list in the script's header); a path under `/usr`, `/etc`,
`/proc`, `/sys`, `/dev`, `/run` or `/tmp`; an overlap between target,
scratch and venv; a symlinked scratch, one not owned by you, one another user
can write by its mode bits, or one carrying any access ACL; and loader
variables (`--env LD_*`). The full list is in the header. The credential
directories are a list, not a rule: a directory under home that is not on
it (a browser profile, say) is accepted as a target.

What it does not cover:

- **The kernel.** Target code runs on the host kernel. Since 2026-12-30 a
  seccomp filter narrows what it can call, and it is a deny list, not an
  allow list: everything it does not name still reaches the kernel. It
  denies the keyring calls, `ptrace` and reading another process's memory
  or descriptors, `bpf`, `io_uring`, `perf_event_open`, `userfaultfd`, the
  `kexec` loads, file handles, making or entering a namespace, a few
  `ioctl` requests that load kernel modules, and every socket family but
  Unix, IPv4, IPv6 and route netlink. A kernel exploit is still out of
  scope. For code you believe is actively hostile, use a virtual machine.
- **Tools that trace.** With `ptrace` denied, `strace` and `gdb` cannot
  attach inside, and LeakSanitizer does not run: pass
  `--env ASAN_OPTIONS=detect_leaks=0` for an AddressSanitizer build.
- **Every run before the filter.** Until 2026-12-30 a sandboxed command
  could use the session keyring of whatever started it, and could open a
  `socket(AF_VSOCK)` although the sandbox had no network: neither is
  something a namespace closes.
- **A socket file already inside a bound directory.** The network is cut,
  but a Unix socket that exists under the target, venv or scratch can
  still be connected to; the read-only mount does not stop that. Don't
  point the sandbox at a directory holding live sockets.
- **Your keyrings, in part.** The command gets a new, empty session
  keyring, and the filter refuses `keyctl`, `add_key` and `request_key`.
  Measured by the selfcheck: a key the starting session holds, viewable by
  its possessor only, does not show in `/proc/keys` inside, and the three
  calls fail. A key that any process of your user may view is still listed
  there by its description; its payload needs `keyctl`, which is denied.
  Don't run audits from a session that holds keys. If the filter fails to load, nothing runs.
- **Your terminal.** stdin is passed through, so a command run from a
  terminal can read what you type there. Redirect stdin from `/dev/null`
  when you don't mean to feed it.
- **A hostile process running as your own user outside the sandbox.** It
  can already read and change your files. Two checks narrow that case
  anyway: the target, scratch and venv are held open on descriptors from
  the check to the launch, and a guard inside the sandbox compares each
  mounted directory's device and inode with the one that was checked
  before the command runs. The guard is there because bubblewrap 0.9.0's
  `--ro-bind-fd` reads the descriptor back to a path name and mounts the
  name (seen in `strace`), so a descriptor alone does not pin the
  directory.
- **The agent that drives the audit.** An agent with a shell as your user
  can run anything outside the sandbox. [The guard](#the-guard) refuses
  its ordinary mistakes and does not contain it. Review what it lands. While a run is live the skill is
  installed for the whole account, so every other session of that user
  sees it too.

## Setup on Ubuntu 24.04

Prerequisites: at least two CPUs (the CPU control cannot be measured on
one), a systemd user manager for the account and `XDG_RUNTIME_DIR` set
(a normal login gives both; under `su` or `sudo -u`, run
`loginctl enable-linger USER` and export
`XDG_RUNTIME_DIR=/run/user/$(id -u)`, or nothing starts), `/usr/bin/python3`
(every run uses it for the ACL check), the persistent user journal Ubuntu has by default (the
memory and wall-clock controls read the scope's result from it), and
`bubblewrap`.

Ubuntu 24.04 refuses unprivileged user namespaces to any program without
an AppArmor profile (`kernel.apparmor_restrict_unprivileged_userns = 1`),
and no profile attaches to `/usr/bin/bwrap` by default, so bwrap fails with
"setting up uid map: Permission denied". Canonical ships a profile for it,
disabled, in the `apparmor-profiles` package. Installing that package also
installs other profiles into `/etc/apparmor.d/`, so take the one file out
of the package instead:

    d=$(mktemp -d) && cd "$d"
    apt-get download apparmor-profiles
    dpkg-deb -x apparmor-profiles_*.deb x
    sha256sum x/usr/share/apparmor/extra-profiles/bwrap-userns-restrict
    sudo install -m 0644 -o root -g root x/usr/share/apparmor/extra-profiles/bwrap-userns-restrict /etc/apparmor.d/
    sudo apparmor_parser -r /etc/apparmor.d/bwrap-userns-restrict
    cd - && rm -rf "$d"

In `4.0.1really4.0.1-0ubuntu0.24.04.9` the file's sha256 starts
`11d39094f044f0cd`; a later package may differ, so read it before loading.
In that profile bwrap keeps its capabilities inside its namespace and its
children run with none. It applies to every user's bwrap on the machine,
not only yours: it relaxes Ubuntu's user-namespace restriction for bwrap
host-wide. The installed file belongs to no package, so updates never
replace it; repeat these steps to take a newer one.

Then, as the user who will run audits, from the repository root:

    tools/security-audit-sandbox.sh selfcheck

Every line must read `ok`; the `refusals` line names any case it had to
skip (no supplementary group, no `setfacl`), so read it. Run it again after any bwrap, kernel or
AppArmor change. The run script refuses to set up a sandboxed run unless
the selfcheck passes.

## Running a command

    tools/security-audit-sandbox.sh run \
      --target DIR --scratch AGENT/scratch [--venv DIR] [--env NAME=VALUE]... -- CMD [ARGS...]

`defaults` prints the limits (512 MiB memory, 2 cores, 120 s, 128 tasks,
64 MiB per file, 128 MiB disk, 1024 KiB each of stdout and stderr); each
has a flag. The disk may be at most half the memory (tmpfs pages are
charged to it) and the file size at most the disk, so raise `--mem` with
`--disk`.

The exit status is the command's own, except:

- 125: the sandbox could not start, CMD cannot be run, or a bound
  directory is not the checked one;
- 137: the wall clock or the memory limit killed it, or it died by a
  signal with no exit status;
- 143: the wrapper was interrupted;
- 2: usage, or a refused path (nothing ran, and no summary line).

A command can return any of these itself, and it can also print lines
that look like the wrapper's notes, so neither the number nor a note proves
the cause when the command is hostile. Only the final `sandbox: exit N
after ...` line is certainly the wrapper's: it is written after the
command's output has been drained. The notes, written just above it, are
`memory limit ... reached`, `wall clock ... reached`, `killed by signal N
with no exit status`, `setup failed`, `bwrap never started`, `mounted is not
the checked directory` and `cannot run`. An interrupt (143) prints
`interrupted; killed` and no final line; a refusal (2) and a failure to
make the wrapper's own temporary files (125) print no final line either.
A memory kill of a child process while the command itself still exits
returns the command's status with the memory note. Hitting the file-size
limit gives 153 (death by `SIGXFSZ`), or the command's own `EFBIG` error if
it ignores that signal, with no note.

## The guard

`audit-agent-guard.py` acts only on a subagent whose type is `auditor`.
The guide ships no such agent file: make one, `.claude/agents/auditor.md`,
with `name: auditor`, a `description` and `tools: Read, Bash` in its
frontmatter (without a `description` Claude Code skips the file), and spawn
every audit role as it. A role spawned as another type is not guarded, and
the scan then fails the run on what it did outside the rules. Wire the hook
in `.claude/settings.json`:

    {
      "hooks": {
        "PreToolUse": [
          {
            "matcher": "Bash|Read",
            "hooks": [
              {
                "type": "command",
                "command": "python3 -I \"${CLAUDE_PROJECT_DIR}/tools/claude-hooks/audit-agent-guard.py\"",
                "onFailure": "block"
              }
            ]
          }
        ]
      }
    }

`onFailure` needs Claude Code 2.1.295 or later
([hooks reference](https://code.claude.com/docs/en/hooks), read
2026-12-23). With `block`, a missing or broken script stops every Bash and
Read call in the project, not only an auditor's, so commit the script and
the setting together. Then try it: have a real `auditor` run
`python3 -c 'print(1)'` and see it refused.

It allows reads only under `~/.cache/security-audit/<run>/`, the layout
`security-audit-run.sh setup` makes: the target, and the run's `out/`. A
target kept anywhere else is refused, for the sandbox call too. Agents call
the sandbox by its absolute path, or as `tools/security-audit-sandbox.sh`
from the root of the checkout that holds the hook.

It reads the text of a command and catches a model's mistakes. It does not
stop an agent that means to get round it, and its header lists the known
gaps.

One harmless call can cost a landing. An agent that ran
`security-audit-sandbox.sh` with no arguments, which only prints its
usage, made `check` fail and so blocked `land`. There is no override.

## What repeated runs taught

From re-audits here between 2026-11-21 and 2026-12-28. The skill's
method has a parent agent spawn reconnaissance agents, then hunters that
look for defects, verifiers that reproduce each one, and a critic;
`land` copies a finished run's records into the repository.

- **Scope a re-audit from what earlier runs covered, not from a summary.**
  Compare the file list with every landed run's `target_files`. A README
  here said four batches had been audited, and one had never been in any
  run's targets. An earlier run's own fixes had not been hunted either.
- **A second run on one day needs its own landing name.** `setup` builds
  the run id from the part, the date and a counter, and the counter
  starts again once a run is torn down. Name each later landing yourself:
  `land` refuses a directory that exists.
- **The reproduction harness stays as it is.** One verifier wrote its fix
  check over its own `harness.py`, and the promoted file no longer
  matched its output. Hunters repeatedly ran the deciding check from a
  second file, which is not promoted, so that check stood as a source
  read. Say both in the briefs: the deciding run is `harness.py`, and a
  fix check goes in a name that is not on the promotion list.
- **A test written for an audit's fix goes into the next run's scope.**
  One was a denylist where an allowlist belonged, and the next run
  confirmed it.
- **When a fix states an invariant, the next run checks every caller.**
  One fix put "nothing changes the screen while an approval is pending"
  in one function; the next run found a second path to the same sink.
- **Read the verifier's fix, not the hunter's.** One hunter's fix would
  have mislabelled the owner's own uses of the same operation; the
  verifier found it.
- **Build the backlog from every run's ledger, not the last report.** A
  short script over every landed `coverage-ledger.json`, listing deferred
  and blocked units, found about fifteen that no later run had taken up.
- **Send a question about vendor behaviour to the official docs before
  its verifier.** One fetch of the vendor's permissions page settled a
  lead, and its verifier rejected it in 28 seconds. Count the fetch in
  the budget.
- **A check on the live tree must not set off the finding.** Looking for
  planted gitlinks, the parent used `git ls-files -s` and `find`. `git
  status` would have run any planted `core.fsmonitor`.
- **Name the command behind a fact the owner gives.** "Nothing uses that
  port" came from a grep for the number, and the code passed the port as
  a variable.
- **Ask the verifier for the honest trigger.** One finding was filed as an
  attack; asked whether legitimate use does it too, the verifier showed
  that the operator's own second command did.
- **Check that the user can reach a repair a fix names.** Two records
  named a route that existed and that no page called.
- **Give hunters the full artifact path,** `agents/<id>/artifacts/<file>`.
  Four of five wrote the bare file name, and the ledger check failed.
- **`git archive` applies end-of-line attributes,** and the check that the
  target's files match their commit then fails. `* -text` in the target's
  `.git/info/attributes` before setup avoids it; remove it after teardown.
- **Run a control.** A harness that also fires on the safe variant has
  found the call, not the fault. Cap that verdict at `needs_validation`.
- **Sweep each confirmed root cause.** In one run the sweep found the
  top finding. Four reconnaissance agents and five hunters had read the
  parser that held it and missed it. The sweep brief split the confirmed root cause
  into its contributors and asked for each one elsewhere.
- **A budget of 10 covers one unit:** four reconnaissance agents, one
  hunter, two verifiers and one critic, with two in reserve.

## The skill

The skill is not published here. The run and briefs scripts read it from
`tools/security-audit-skill/` beside them: the contents of the skill
repository's `skills/security-audit/` plus its `LICENSE`, at commit
`c1c8a8c1471069fb0e188eeaff69b8e8db6564a8`, committed into your own
repository. Setup refuses the directory when it has no tracked files or
an uncommitted change. The commit recorded in a run's metadata is the
constant `SKILL_COMMIT` in `security-audit-run.sh`, not read from the
copy: if you vendor another commit, change it too; a different commit may
also change the layout the scripts read. The sandbox and the promote tool
need none of this. The skill is installed into `~/.claude/skills/` for a
run and removed after: its description matches any security question, so
a standing install would change every agent's security answers.
