# The agent as its own user

[Back to the README](../README.md). The agent server runs the agents under
a Unix account of their own, locked, with no password and a sudo allowlist,
and the operator keeps a separate account with full root. This page is the
why, the account, the allowlist, and what moving an existing install cost.
Written from the move made here on 2026-10-25 (Ubuntu Server 24.04, sudo
1.9.15p5, adduser 3.137, git 2.43.0, Claude Code 2.1.310); a claim that
was not exercised says so.

## Why

When the agent and the operator are one Unix user, the agent can write
everything the operator's own logins run. Three concrete routes from
there to the operator's access, each closed by the split and by nothing
else:

- `~/.ssh/authorized_keys` is the operator's. The agent can add a key: a
  new way in, which the stop rule exists to prevent and cannot.
- `~/.local/bin` is first on `PATH`, and `~/.bashrc` runs at every login.
  A `sudo` placed there, or a line in `~/.bashrc`, runs at the operator's
  next login and can take the password. A short sudo timestamp
  (`timestamp_timeout=0`) closes the shared-terminal cache, not this.
- The operator's shell history, `sudo` group membership and anything else
  kept in `$HOME` are readable and writable by the agent.

What the split does **not** do: take credentials away from the agent. The
git token, the Claude login and the deploy keys are the agent's working
credentials and move with it. After the split the agent holds all of its
own and none of the operator's.

It also does not stop the agent doing, as itself, anything its allowlist
and its credentials allow. Since 2026-12-26 the sudo allowlist is held
against more than an accident (a stray `sudo systemctl restart ssh`):
against a session steered by content it read, which must not reach root
through sudo. That is the aim of the agent server's sudo list alone. A
steered session still has the agent's files and credentials, and a deploy
target's allowlist reaches root in one step by design
([the web server](web-server.md#the-deploy-account)).

## The account

As the operator, root. HOST is the machine's name, to replace. Paste the
block whole:

```sh
if [ "$(hostname)" = HOST ] && [ "$(id -u)" = 0 ]; then
  adduser --disabled-password --comment "agent on agent-server" claude &&
    usermod -aG dialout,plugdev claude &&      # only what the hardware needs
    usermod -aG systemd-journal claude &&      # reads the logs without sudo
    loginctl enable-linger claude ||           # its user units start at boot
    echo "FAILED: read the lines above"
else
  echo "WRONG HOST or not root: $(hostname), nothing run"
fi
```

- `--comment`, not `--gecos`: adduser 3.137 deprecates the latter (its man
  page).
- Groups: only the ones the work needs (here, serial ports, USB devices
  and the journal). Not `sudo`, `adm` or `lxd`. On 24.04, adduser adds
  nothing else by default; check with `id claude`.
- `git config --global safe.bareRepository explicit`, as the agent. Git
  then uses a bare repository only when named with `--git-dir` or
  `GIT_DIR` (from git 2.45, also one it finds inside a `.git` directory:
  the 2.45.0 release notes), so a bare layout written somewhere in a working tree does not
  get its config run when a session starts git inside it
  ([git-config](https://git-scm.com/docs/git-config#Documentation/git-config.txt-safebareRepository),
  read 2026-12-17; [incidents](incidents.md), 2026-12-11). On git 2.43.0,
  `git status` inside such a layout fails with "cannot use bare
  repository".
- The home is `0750` (`HOME_MODE` in `/etc/login.defs`), so the operator's
  account cannot read the agent's files and the agent cannot read the
  operator's. Both directions matter: see `git worktree repair` below.
- `passwd -S claude` shows `L`: locked, no password. The ways to become it
  are root, `sudo -iu claude` from an account that has sudo, an SSH rule
  that admits it, or a key in its own `authorized_keys` (it has none here).
- That last one is open by default: the file is the agent's, so a session
  can write a key there (whether sshd then admits this locked account was
  not tried here). `AllowUsers OPERATOR` in an sshd drop-in closes it for
  sshd (OPERATOR here, HOST above, and YOU, ALIASES, TARGET, EXISTING and
  BACKUP further down, are upper-case words to replace), whatever keys the account holds. Tailscale SSH is served by
  `tailscaled`, not sshd, and is left alone. Installed here 2026-12-26
  (Ubuntu 24.04); a refused login was not tried. The cost: the agent's
  account can never log in over plain sshd, with Tailscale down too.

Then, as that user and at a terminal, once: run `claude` in the repository
to accept its trust prompt (workspace trust is keyed by path in
`~/.claude.json`, per user), and check `claude auth status`. The login file
was copied here when the install was moved. `claude auth login`, run
in an SSH terminal as the agent's account, was tried later (2026-11-26,
Claude Code 2.1.330):
it prints a URL to open on another device and asks for the code pasted
back.

The Remote Control unit from [the agent server](agent-server.md) runs
under this account, with `%h` and `$HOME` in its paths and lingering on.
The operator's account runs no agent at all. Two things measured on the
way:

- `claude remote-control` mints a new environment per process start, so
  the phone lists a new entry; sessions started from the old account's
  entry go nowhere.
- A copied checkout had no `origin/HEAD`, and remote sessions then worked
  on a generated branch instead of `main`. `git remote set-head origin
  main` once, as the agent.

**Reaching the agent's terminals.** The operator's account cannot enter
`/home/claude`, so a bare `tmux attach` no longer works. Three options,
the owner's choice: `sudo -u claude tmux attach -r -t main` (read-only; a
password each time if the operator's sudo timestamp is off), a Tailscale
SSH rule whose `users` names the agent's account, or one narrow sudoers
line, `YOU ALL=(claude) NOPASSWD: /usr/bin/tmux`.

## The sudo allowlist

[`host/90-agent-allowlist`](../host/90-agent-allowlist) is the file,
generalised from the live one. On 2026-12-26 what it is held against
changed, from accidents to a session steered by content it read. The live
list went from 31 entries to 15, all exact command lines, with no regular
expression; the template has 14, leaving out a read for a service of this
host's own. The live list was tested with `sudo -n -l` probes, so that is
the aim and not a proof. Its shape:

- **Exact arguments only.** `""` means "no arguments" (sudoers(5),
  1.9.15p5), and a command written bare takes any. That mattered: the LVM
  listings and `true` were bare, and `lvs --config` can point LVM's log
  at a path of the caller's choosing. Run without sudo, it created the
  named file with the argument's text in it before stopping at a lock
  (LVM 2.03.16, measured 2026-12-26). Under a bare sudoers entry root would do the
  same (inferred; not run as root). The listings kept are `lvs ""` and
  `vgs ""`, beside `ufw status`, `sshd -T` and `-t`, the two ufw rule
  files and `ss -tulpn`.
- **Logs are not sudo's.** In the `systemd-journal` group the agent runs
  `journalctl` and `systemctl status` without sudo, and `journalctl -k`
  in place of `dmesg`. The group reads every journal. Only processes
  started after the change have it: here the agent's sessions got it at a
  reboot. `ss -tulpn` stays on the list because without sudo it names the
  process only for the account's own sockets.
- **Packages: the agent chooses when, never what.** It has `apt-get
  update`, which takes no `-o`, and one upgrade line, `apt-get -y
  --no-remove --with-new-pkgs -o Dpkg::Options::=--force-confdef -o
  Dpkg::Options::=--force-confold upgrade`. Installs by name are the
  owner's. The upgrade still runs, as root, the maintainer scripts of
  whatever the configured sources offer.
- **The two `-o` options** are there for dpkg's question about a changed
  config file, which offers a shell that would be root's. That this is a
  way to root is a hypothesis. With the options the upgrade does not stop
  at that question and keeps a file you changed, so look for
  `*.dpkg-dist` after a pass. No pass has met the prompt, so the options
  are not exercised.
  `ucf` has a prompt of its own that they do not reach; here
  `conf_force_conffold=YES` in `/etc/ucf.conf` is set for it, from reading
  the source of `ucf` 3.0043+nmu1, not exercised.
- **A version named with `=` gets past an apt pin.** With `Pin-Priority:
  -1` and `apt-cache policy` showing no candidate, `apt-get -s install
  NAME=VERSION` still planned the install (apt 2.8.4, 2026-12-26,
  simulation only). It holds for whoever installs, and for any rule that
  lets `=` through.
- The agent's line is `claude ALL=(root) NOPASSWD: ALIASES`. Nothing in
  the file names the operator, who keeps full root through `%sudo` in
  `/etc/sudoers`, with a password.
- Check a command with `sudo -n -l COMMAND` as the agent: it prints the
  command if it would be allowed and runs nothing. The template's header
  lists what to probe. The live file also has an offline test (it parses,
  and holds exactly the expected entries), which is not published.
- Installing by name, now the owner's job, has a side effect. Installing
  by name a package that is not installed yet marks it
  manual, and autoremove leaves manual packages alone: when you request a
  package, apt marks it manually installed and what it pulls in as
  automatic (apt-mark(8), apt 2.8.4, read 2026-12-03). Here a run that
  named seven new kernel packages left all seven in `apt-mark
  showmanual` until the operator ran `apt-mark auto` on them, while each
  already-installed library it upgraded by name kept its automatic mark
  (Ubuntu 24.04, apt 2.8.4ubuntu0.1, measured 2026-11-29). So name only
  packages that already have an installed version (an `Inst` line of
  `apt-get -s full-upgrade` whose third field starts with `[`), diff what
  that by-name install would pull in against the full plan with
  `apt-get -s` before running it, and diff `apt-mark showmanual` before
  and after. That method was exercised once, on a plan of 27 upgrades and
  no new package. *Hypothesis, not yet seen:* on a plan with a new
  kernel, the new packages come in through the upgraded metapackages and
  are marked automatic; the two diffs show whether they did.

**Before this the list was regular expressions**, and two of its failures
still matter wherever a pattern is used. The first version was wrong four
ways, found by a cold review of this page that read the expressions, not
the comments, and each confirmed with `sudo -n -l` on the installed copy:
`systemctl -p status restart ssh` passed, `journalctl` and `dmesg` with
free arguments could empty the logs, `ss -K` closes sockets, and a package
name could end in `-`, apt's remove syntax, so `install openssh-server-`
would have removed sshd. The corrected forms were wrong again, found before
any host ran them by matching each with the C library's `regcomp`, the
engine sudo uses. An empty argument (`journalctl -u ssh ""
--vacuum-time=1s`) leaves a double space in the joined arguments, and a
free-argument class that began `[^-]` matched the second space; that sudo
keeps the double space was measured with `sudo -n -l`. A package version
could still end in `-`. (`ss -D FILE`, which writes a file as root, was the
third.) Write the probes you mean to refuse into the install steps and run
them after every install.

**Installing it is the one lockout point.** A parse error in any file
under `/etc/sudoers.d` makes sudo refuse every invocation; root has no
password on Ubuntu by default; nobody sits at the box. Measured here: two
files that both define an alias of the same name (`BOX_READ` in each) do
not parse, `visudo -cf` on the new file alone passes, and the tree then
refuses. An empty file passes `visudo -cf` too: here one was installed over
the allowlist on 2026-12-28 and the agent had no sudo rules until the owner
reinstalled ([incidents](incidents.md)). So:

1. Take the file from the repository's source, never from a fetch. As
   root, copy it to `/root`, compare its sha256 **and byte count** with the
   source's, print it, and install from that copy. Reading the print is the
   check; the hash only shows the copy is the file named. The agent can
   write the directory it came from, and cannot write `/root`.
2. Run the block below as root, whole. HOST is the machine's name, to
   replace. It checks the new file together with `/etc/sudoers` (its include
   lines removed, so that an alias defined there counts too) and every other
   file under `/etc/sudoers.d`, and the check, the install and the last
   `visudo -c` are one `&&` chain, so a file that fails the check is not
   installed. It serves both cases. **A first install** goes **beside** an
   earlier file, never over it: the two must name their aliases apart, or
   the check stops the block. **An update** of the installed copy goes
   **over** it: beside it the two would not parse, so the block leaves that
   copy out of the check and first saves it in `/root` under a dated name,
   which it prints. A later run saves under a new name and leaves that one
   alone. The name `90-agent-allowlist` must therefore be free, or hold an
   earlier copy of this file. A fresh host with no earlier file runs the same
   block. A backup file that sudo would skip is checked too; move it out if
   it stops the block. One limit: a new file that holds only comments passes
   every check, and reading the printed copy (step 1) is what catches it.
   This block has run against scratch copies only (visudo 1.9.15p5; the
   root test, `install` and the last `visudo -c` stood in for), not as root
   on a host.

   ```sh
   if [ "$(hostname)" = HOST ] && [ "$(id -u)" = 0 ]; then
     new=/root/90-agent-allowlist
     dest=/etc/sudoers.d/90-agent-allowlist
     main=/etc/sudoers
     bak=$new.before-$(date -u +%Y%m%dT%H%M%SZ)
     ok=yes; others=(); t=
     [ -f "$main" ] && [ -r "$main" ] || { echo "cannot read $main"; ok=no; }
     [ -d /etc/sudoers.d ] && [ -r /etc/sudoers.d ] || ok=no
     for f in /etc/sudoers.d/*; do
       [ -e "$f" ] || [ -L "$f" ] || continue
       [ "$f" = "$dest" ] && continue
       if [ -f "$f" ] && [ -r "$f" ]; then others+=("$f"); else echo "cannot read $f"; ok=no; fi
     done
     [ "$ok" = yes ] && test -s "$new" && t=$(mktemp) &&
       { awk '!/^[[:space:]]*[#@]include(dir)?[[:space:]]/' "$main" &&
         awk 1 "${others[@]}" "$new"; } > "$t" &&
       visudo -cf "$t" &&
       { [ ! -e "$dest" ] || { [ ! -e "$bak" ] && cp -p "$dest" "$bak" &&
           echo "earlier copy saved as $bak"; }; } &&
       install -m 0440 -o root -g root "$new" "$dest" &&
       visudo -c || echo "FAILED: keep this shell open and read the lines above"
     rm -f "$t"
   else
     echo "WRONG HOST or not root: $(hostname), nothing run"
   fi
   ```

   Do not feed the check from a `cat` pipe: a file `cat` cannot read drops
   out of the input and the check still passes (`cat` of a missing file
   piped into `visudo -cf -` printed `stdin: parsed OK` and exited 0).
3. The undo is kept apart from the install: pasted together here on
   2026-12-26, an undo line restored the old file straight after the
   install. Paste one of these only to take an install back, in the root
   shell that is still open. Every block for root goes inside a host check
   ([below](#root-runs-no-agent-owned-file-unattended)).

   After a **first install** (the block printed no saved name), remove the
   file:

   ```sh
   if [ "$(hostname)" = HOST ] && [ "$(id -u)" = 0 ]; then
     rm /etc/sudoers.d/90-agent-allowlist && visudo -c ||
       echo "FAILED: keep this shell open and read the lines above"
   else
     echo "WRONG HOST or not root: $(hostname), nothing run"
   fi
   ```

   After an **update**, install the saved copy over it. BACKUP is the whole
   name the install block printed:

   ```sh
   if [ "$(hostname)" = HOST ] && [ "$(id -u)" = 0 ]; then
     old=BACKUP
     test -s "$old" &&
       install -m 0440 -o root -g root "$old" /etc/sudoers.d/90-agent-allowlist &&
       visudo -c || echo "FAILED: keep this shell open and read the lines above"
   else
     echo "WRONG HOST or not root: $(hostname), nothing run"
   fi
   ```
4. Hold the root shell open in its own window until a second login has
   proven sudo. From that login prove:
   `sudo -v` as the operator asks for and takes the password; as the
   agent, `sudo -n -l` prints the allowlisted forms, `sudo -n /usr/bin/id`
   is refused, and so is each probe the file's header names.
5. After a first install beside an earlier file, only then remove that
   file, `/etc/sudoers.d/EXISTING` (EXISTING is its name, to replace), and
   run `visudo -c` again.

Know your second way to root before sudo breaks, and test it. Here it is
recovery mode at the machine's screen, chosen on 2026-11-09 and not yet
recorded as tested. `pkexec` over Tailscale SSH was tried that day: it
took the password, then refused with "No session for cookie" (polkit 124
on Ubuntu 24.04; the cause was not pursued).

Keep the source of the file in the repository and have a check compare
`sudo -n -l` against it, both ways, so a hand edit of `/etc/sudoers.d`
cannot leave the source behind.

## Root runs no agent-owned file unattended

Found while inventorying the move: a nightly root timer ran a backup
script straight out of the agent's checkout. The agent could edit what
root runs next, one step to root and outside the allowlist entirely;
after the move it would have been root executing a file owned by an
unprivileged user, which is worse. The rule: a script root runs on a timer
or at boot is a root-owned copy in `/usr/local/sbin`, installed by an
installer that refuses an uncommitted source, and the unit points there.
The same holds on every deploy target ([the web server](web-server.md)).

An installer or an update script the operator runs by hand under `sudo`
from the agent's checkout is still an agent-owned file running as root.
That is a deliberate exception, and it has a condition: the operator reads
it, or diffs it against the commit that was reviewed, before running it.

A block of commands the agent writes for the operator to paste goes
whole inside a host check: `if [ "$(hostname)" = HOST ]; then ...;
else echo "WRONG HOST: $(hostname), nothing run"; fi`, with HOST the
machine's name; a block for root also tests `[ "$(id -u)" = 0 ]`, as the
install block above does. A check of the
form `[ "$(hostname)" = HOST ] && id -un` gates only `id -un`, and here
blocks pasted on the wrong machine ran on past it
([incidents](incidents.md)). One block per decision: what the operator
must read before going on ends it.

## Moving an existing install

New installs skip this: create the account first. Moving one, by copy, in
place, with the old tree left untouched until every proof passed:

- **A Python venv is not movable.** Its scripts carry an absolute shebang
  ("environments are inherently non-portable", Python 3.12 docs, venv,
  How venvs work). `pip freeze` each one first, then recreate at the new
  path and diff the freeze. One made with `--system-site-packages` froze
  80 distribution-packaged lines PyPI does not serve; rebuild it with the
  flag and only the local packages.
- **Build caches record absolute paths** (CMake, waf, PlatformIO, Gradle).
  Leave them behind with rsync excludes and build clean when next needed.
- **`git worktree repair`** follows the copied `gitdir:` lines and
  rewrites whatever they point at. Run as the agent with the old tree
  unreadable (`0750`), it repairs the copy and leaves the old one alone;
  run where the old tree is reachable, it rewrites the old tree's files
  (scratch test). Count your worktrees first: the plan said five, there
  were seven.
- **Per-user Claude state** is keyed by path and by process: the
  path-keyed history, sessions, daemon files and tokens stay behind; the
  login and settings move. Grep the copy for `*.key`, `*token*` and the
  credentials file before going on; it should print nothing.
- **Symlinks** in `~/.local/bin` are absolute; rewrite them in one loop
  and diff the listing against the one taken before.
- **Credentials move by hand**, by the owner: the git token, the Claude
  login, the deploy keys with `~/.ssh/config` and `known_hosts`. Not
  `authorized_keys`: that is the operator's way in and stays put.
- **Rollback** until the old copy is retired: stop the new unit, put the
  root files back (the sudoers file from its source in the repository,
  the rest from their captured texts), start the old unit. No LVM
  snapshot: the untouched old tree is the data rollback, and a snapshot
  held across a 30 GB copy would fill its copy-on-write space.

**The proofs before retiring the old copy**, each run, not assumed: the
operator's own logins over LAN and tailnet and `sudo -v`; the agent's
`sudo -n -l` and a refused `sudo -n id`; each deploy key with
`ssh -o BatchMode=yes TARGET true`; the git token with `curl` against the
repository's API URL before any `git` command (the `store` helper erases
the file on a failed auth), then a dry-run push; every venv's selftest; a
browser launch; the worktree listing; the Remote Control bridge in the
debug log and a session from the phone landing in the new home; the
config capture rerun as the agent and committed; a reboot, then the
bridge and the repo check again; and a grep of the tracked tree for the
old home path, with the remaining hits listed and explained (dated logs
and data files stay as written).

A deferred-reboot script that counts the agent's sessions must count the
new user's. Writing this list found that a display manager's greeter
session had held every pending reboot off for ten days on a headless
server ([incidents](incidents.md)).
