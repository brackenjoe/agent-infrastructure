# host

Working copies of the agent server's hand-made files, from the live box with
the paths and names replaced: `$HOME/agents` is the repo root, `agent-server`
the Remote Control name, `claude` the agent's account. [The agent
server](../docs/agent-server.md) and [the agent as its own
user](../docs/agent-account.md) say why each exists. The unit here drops the
live one's `network-online.target` lines, which do nothing in a user unit;
the loop backs off instead. `failed-marker@.service` is a system unit:
do not copy its `Protect*` and `Private*` lines into a user unit and
count on them, since there some were accepted and not applied, and
others stopped the unit from starting
([the agent server](../docs/agent-server.md), lessons). MIT, like the
rest of the code here. `data-space` and its two units come from another host of the same setup, with
its hard-coded mount path replaced by the template instance. The `reboot-gate`
files come from that same other host, where the kit they were made from has
rebooted the host on its timer. This copy replaces that kit's service names
with configuration and differs from it in three places that have not yet
rebooted a host (the install notes below name them).

| File | Goes to | Does |
|---|---|---|
| `90-agent-allowlist` | `/etc/sudoers.d/`, mode 0440, root | everything the agent's account may run as root, as exact command lines: a few reads, `apt-get update` and one `upgrade` line, no install by name; logs come through the `systemd-journal` group instead. A first install goes beside any existing file, an update of this one over it (its header has the probes; the commands to install and undo are on [the account page](../docs/agent-account.md#the-sudo-allowlist)) |
| `claude-remote.service` | the agent's `~/.config/systemd/user/` | starts the Remote Control loop in tmux at boot; `KillMode=process` keeps other tmux sessions alive on stop |
| `claude-remote-loop.sh` | the agent's `~/.local/bin/`, executable | refuses to run in an untrusted directory, then keeps `claude remote-control` running with back-off |
| `claude-tmux.bash` | append to the agent's `~/.bashrc` | a bare `claude` over SSH attaches to or creates a tmux session |
| `99-lid.conf` | `/etc/systemd/logind.conf.d/` | a laptop keeps running with the lid shut |
| `60-panic-reboot.conf`, `61-lockup-panic.conf` | `/etc/sysctl.d/` | a panic or detected lockup reboots the box |
| `10-hardening.conf` | `/etc/ssh/sshd_config.d/` | no password or root logins, no agent or TCP forwarding, and an `AllowUsers` line, shipped commented out, that keeps the agent's own account out of sshd; sorts before `50-cloud-init.conf`, whose `yes` would otherwise win |
| `failed-marker@.service` | `/etc/systemd/system/` | a hardened oneshot: when a unit that names it in `OnFailure=` fails, it writes the time into `/var/lib/fleet/failed/<unit>`; it sends no notification and holds no credential, so give the agent a check that lists that directory (in its status script, or a rule in `CLAUDE.md`), and it removes a marker once it has recorded the failure |
| `failed-marker.tmpfiles.conf` | `/etc/tmpfiles.d/failed-marker.conf` | creates that directory, 0775 root:claude, so the agent's account can delete a marker without sudo |
| `data-space` | `/usr/local/sbin/`, mode 0755, root | exits 0 if a mount point is under a percent-used threshold, 1 at or over it, 2 on error; it counts root-reserved blocks as used, so on ext4 (5 % reserved by default) it can read higher than `df`, and refuses a path that is not a separate mounted filesystem |
| `data-space@.service` | `/etc/systemd/system/` | a hardened oneshot that runs `data-space` on one volume; the instance is the mount path, `systemd-escape --path /srv/data` gives `srv-data`; the threshold is 80 unless a drop-in sets `DATA_SPACE_THRESHOLD` |
| `data-space@.timer` | `/etc/systemd/system/` | starts that service 10 minutes after boot and every 5 minutes after |
| `test-data-space.sh` | run in place | offline test of the script; stubs `df`, `mountpoint` and `stat` and contacts nothing; the units are only linted |
| `reboot-gate` | `/usr/local/sbin/`, mode 0755, root | reboots the host when `/var/run/reboot-required` is set and nothing is in flight: no login session, no apt or dpkg work, no listed busy unit running more than one process; otherwise it waits up to 30 minutes and defers to the next window; it fails closed, so a probe that errors blocks the reboot; `--dry-run` runs unprivileged, prints every reading and the decision, and changes nothing |
| `reboot-gate-health` | `/usr/local/sbin/`, mode 0755, root | after each boot, polls up to 180 seconds until the configured services are active, the configured ports answer the expected HTTP code, the optional tunnel endpoint is ready, and `systemctl --failed` is empty; with nothing configured, healthy means only "no failed unit"; it writes the verdict to `/var/lib/reboot-gate/last-boot` and exits 1 on a fail |
| `reboot-gate.service` | `/etc/systemd/system/` | runs `reboot-gate` once, after the apt units; `BUSY_UNITS` is set by a drop-in |
| `reboot-gate.timer` | `/etc/systemd/system/` | starts that service daily at 07:30 UTC; the only place the time is set, so read `systemctl cat apt-daily-upgrade.timer` and pick a time after its window |
| `reboot-gate-health.service` | `/etc/systemd/system/` | runs `reboot-gate-health` at boot; its checks are set by a drop-in |
| `99-no-auto-reboot` | `/etc/apt/apt.conf.d/`, mode 0644 | pins unattended-upgrades' own automatic reboot off |
| `test-reboot-gate.sh` | run in place | offline test of both scripts and the units; stubs `systemctl`, `loginctl`, `logger`, `curl`, `uname`, `uptime` and `sync` and contacts nothing; the lock cases hold a real fcntl lock and need python3 |

**As the operator, root** (`sudo -s`; the agent's account has no password
and none of this is on its allowlist). HOST is the machine's name, to
replace. Paste each block whole:

    if [ "$(hostname)" = HOST ] && [ "$(id -u)" = 0 ]; then
      adduser --disabled-password --comment "agent on agent-server" claude &&
        usermod -aG dialout,plugdev,systemd-journal claude &&
        loginctl enable-linger claude || echo "FAILED: read the lines above"
    else
      echo "WRONG HOST or not root: $(hostname), nothing run"
    fi

Then the sudoers file, with the commands in [The agent as its own
user](../docs/agent-account.md#the-sudo-allowlist) (the copy in the file's
header is a comment, not pasteable), and copy the `/etc`
drop-ins above into place. Then:

    if [ "$(hostname)" = HOST ] && [ "$(id -u)" = 0 ]; then
      sysctl --system || echo "FAILED: sysctl --system, read the lines above"
      sshd -t && systemctl reload ssh ||
        echo "FAILED: sshd -t or the ssh reload, read the lines above"
      systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target ||
        echo "FAILED: the sleep masks, read the lines above"
    else
      echo "WRONG HOST or not root: $(hostname), nothing run"
    fi

Test `sshd -t` and a second SSH login before closing the one you are in.

For each unit whose failure should leave a marker (a backup, a tunnel, the
unattended upgrade), a drop-in named after the full unit, suffix included, for example
`/etc/systemd/system/apt-daily-upgrade.service.d/failed-marker.conf`:

    [Unit]
    OnFailure=failed-marker@%n.service

then `systemd-tmpfiles --create /etc/tmpfiles.d/failed-marker.conf` and
`systemctl daemon-reload`. `systemctl show -p OnFailure UNIT` (UNIT is that unit's name) proves it took.

To watch a volume's space, install `data-space`, `data-space@.service` and
`data-space@.timer`, and add the failed-marker drop-in above for
`data-space@.service`. A drop-in on the template covers every instance.
Then, for `/srv/data`:

    if [ "$(hostname)" = HOST ] && [ "$(id -u)" = 0 ]; then
      systemctl daemon-reload && systemctl enable --now "data-space@$(systemd-escape --path /srv/data).timer" ||
        echo "FAILED: read the lines above"
      systemctl start "data-space@$(systemd-escape --path /srv/data).service"
      journalctl -u "data-space@$(systemd-escape --path /srv/data).service" -t data-space -n 1
    else
      echo "WRONG HOST or not root: $(hostname), nothing run"
    fi

The journal line says how full the volume is and whether it is over. To
change the threshold for one volume, make that instance's drop-in directory:

    if [ "$(hostname)" = HOST ] && [ "$(id -u)" = 0 ]; then
      mkdir -p "/etc/systemd/system/data-space@$(systemd-escape --path /srv/data).service.d"
    else
      echo "WRONG HOST or not root: $(hostname), nothing run"
    fi

and put `threshold.conf` in it:

    [Service]
    Environment=DATA_SPACE_THRESHOLD=90

then `systemctl daemon-reload`; `systemctl show -p Environment "data-space@$(systemd-escape --path /srv/data).service"` proves it took.

To reboot a host only when it is quiet, install `reboot-gate`. It needs
`failed-marker@.service` and its tmpfiles step from earlier in this README.
As root, in the directory holding these files:

    if [ "$(hostname)" = HOST ] && [ "$(id -u)" = 0 ]; then
      install -m 0755 reboot-gate reboot-gate-health /usr/local/sbin/ &&
        install -m 0644 reboot-gate.service reboot-gate.timer reboot-gate-health.service /etc/systemd/system/ &&
        install -m 0644 99-no-auto-reboot /etc/apt/apt.conf.d/ &&
        install -d -m 0755 /var/lib/reboot-gate &&
        mkdir -p /etc/systemd/system/reboot-gate.service.d /etc/systemd/system/reboot-gate-health.service.d ||
        echo "FAILED: read the lines above"
    else
      echo "WRONG HOST or not root: $(hostname), nothing run"
    fi

Put the failed-marker drop-in, as shown above, in both directories, as
`failed-marker.conf`:

    [Unit]
    OnFailure=failed-marker@%n.service

Name the units whose running jobs must not be cut in an optional
`/etc/systemd/system/reboot-gate.service.d/busy.conf`, with full `.service`
names (a template instance is written as its name, an at sign, the instance and
`.service`):

    [Service]
    Environment="BUSY_UNITS=app.service worker.service"

and what counts as healthy after boot in an optional
`/etc/systemd/system/reboot-gate-health.service.d/checks.conf`:

    [Service]
    Environment="SERVICES=app web"
    Environment="PORTS=8000 8001"
    Environment="HTTP_EXPECT=200"

`SERVICES` takes names as `systemctl is-active` does, so `app` here and
`app.service` above are both fine. `TUNNEL_READY_URL` is set the same way for
cloudflared's `/ready`. Do not list a service ordered after `multi-user.target`
in `SERVICES`: the health unit is wanted by that target, so the service could
not start until the check ended. Then, before enabling the timer:

    if [ "$(hostname)" = HOST ] && [ "$(id -u)" = 0 ]; then
      systemctl daemon-reload || echo "FAILED: daemon-reload"
      /usr/local/sbin/reboot-gate --dry-run
      systemctl show -p OnFailure reboot-gate.service reboot-gate-health.service
    else
      echo "WRONG HOST or not root: $(hostname), nothing run"
    fi

Read every probe line of the dry run. `OnFailure` shows the expanded name: `failed-marker@` followed by the unit's
own name and a second `.service`, for each of the two units. Then:

    if [ "$(hostname)" = HOST ] && [ "$(id -u)" = 0 ]; then
      systemctl enable reboot-gate-health.service || echo "FAILED: enable"
      systemctl start reboot-gate-health.service; cat /var/lib/reboot-gate/last-boot
    else
      echo "WRONG HOST or not root: $(hostname), nothing run"
    fi

The record should read `result=ok`; the `;` shows it on a fail too. Then:

    if [ "$(hostname)" = HOST ] && [ "$(id -u)" = 0 ]; then
      systemctl enable --now reboot-gate.timer || echo "FAILED: read the lines above"
      systemctl list-timers reboot-gate.timer
    else
      echo "WRONG HOST or not root: $(hostname), nothing run"
    fi

Any login session blocks the window, the operator's own ssh included. So does
a tmux or screen left running from an ssh login, and a desktop login. If
`/var/run/reboot-required` is already set, the host reboots at the next
window. To hold that, `systemctl stop reboot-gate.timer`. A request that
`reboot-gate` first saw 7 or more days ago, in the current boot, fails the
unit when it is deferred again, which is how a host that never finds a quiet
window gets noticed. `BUSY_UNITS` takes full
`.service` names, counts the processes in the unit's cgroup and its child
cgroups, and treats more than one as busy: list only a service that is one
process when idle. Known gaps: the lock probe is tested offline against a real
fcntl lock, but has not been exercised against a live apt run on a host. And
three parts of `reboot-gate` are newer than the kit that has rebooted a host:
the age of a request counted from when it was first seen, the busy unit's
cgroup taken from `systemctl show`, and the lock matched by inode alone. They
have run in the offline test and in `--dry-run` on one Ubuntu 24.04 host, not
through a reboot. Run the dry run and read it before enabling the timer.

**As the agent** (`sudo -iu claude`, then
`export XDG_RUNTIME_DIR=/run/user/$(id -u)` so `systemctl --user` has a
bus): put the unit, the loop script and the shell function in place, then
once by hand in the working directory run
`claude remote-control --spawn=same-dir`, answer `y` to
`Enable Remote Control?` and to the trust question if it asks, and stop it
with Ctrl-C. The unit cannot answer them. Then:

    systemctl --user daemon-reload && systemctl --user enable --now claude-remote

Read the Remote Control pane, not the unit: as the operator,
`sudo -u claude tmux attach -r -t main`.
