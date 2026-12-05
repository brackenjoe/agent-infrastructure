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
rest of the code here. `data-space` and its two units come from another
host of the same setup, with its hard-coded mount path replaced by the template instance.

| File | Goes to | Does |
|---|---|---|
| `90-agent-allowlist` | `/etc/sudoers.d/`, mode 0440, root | everything the agent's account may run as root: reads with fixed flags, and `apt-get -y --no-remove install` by package name; install beside any existing file, never over it (its header has the steps and the probes) |
| `claude-remote.service` | the agent's `~/.config/systemd/user/` | starts the Remote Control loop in tmux at boot; `KillMode=process` keeps other tmux sessions alive on stop |
| `claude-remote-loop.sh` | the agent's `~/.local/bin/`, executable | refuses to run in an untrusted directory, then keeps `claude remote-control` running with back-off |
| `claude-tmux.bash` | append to the agent's `~/.bashrc` | a bare `claude` over SSH attaches to or creates a tmux session |
| `99-lid.conf` | `/etc/systemd/logind.conf.d/` | a laptop keeps running with the lid shut |
| `60-panic-reboot.conf`, `61-lockup-panic.conf` | `/etc/sysctl.d/` | a panic or detected lockup reboots the box |
| `10-hardening.conf` | `/etc/ssh/sshd_config.d/` | no password or root logins, no agent or TCP forwarding; sorts before `50-cloud-init.conf`, whose `yes` would otherwise win |
| `failed-marker@.service` | `/etc/systemd/system/` | a hardened oneshot: when a unit that names it in `OnFailure=` fails, it writes the time into `/var/lib/fleet/failed/<unit>`; it sends no notification and holds no credential, so give the agent a check that lists that directory (in its status script, or a rule in `CLAUDE.md`), and it removes a marker once it has recorded the failure |
| `failed-marker.tmpfiles.conf` | `/etc/tmpfiles.d/failed-marker.conf` | creates that directory, 0775 root:claude, so the agent's account can delete a marker without sudo |
| `data-space` | `/usr/local/sbin/`, mode 0755, root | exits 0 if a mount point is under a percent-used threshold, 1 at or over it, 2 on error; it counts root-reserved blocks as used, so on ext4 (5 % reserved by default) it can read higher than `df`, and refuses a path that is not a separate mounted filesystem |
| `data-space@.service` | `/etc/systemd/system/` | a hardened oneshot that runs `data-space` on one volume; the instance is the mount path, `systemd-escape --path /srv/data` gives `srv-data`; the threshold is 80 unless a drop-in sets `DATA_SPACE_THRESHOLD` |
| `data-space@.timer` | `/etc/systemd/system/` | starts that service 10 minutes after boot and every 5 minutes after |
| `test-data-space.sh` | run in place | offline test of the script; stubs `df`, `mountpoint` and `stat` and contacts nothing; the units are only linted |

**As the operator, root** (`sudo -s`; the agent's account has no password
and none of this is on its allowlist):

    adduser --disabled-password --comment "agent on agent-server" claude
    usermod -aG dialout,plugdev claude
    loginctl enable-linger claude
    # the sudoers file, by the steps in its header
    # the /etc drop-ins above, then:
    sysctl --system && sshd -t && systemctl reload ssh
    systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target

Test `sshd -t` and a second SSH login before closing the one you are in.

For each unit whose failure should leave a marker (a backup, a tunnel, the
unattended upgrade), a drop-in named after the full unit, suffix included, for example
`/etc/systemd/system/apt-daily-upgrade.service.d/failed-marker.conf`:

    [Unit]
    OnFailure=failed-marker@%n.service

then `systemd-tmpfiles --create /etc/tmpfiles.d/failed-marker.conf` and
`systemctl daemon-reload`. `systemctl show -p OnFailure <unit>` proves it took.

To watch a volume's space, install `data-space`, `data-space@.service` and
`data-space@.timer`, and add the failed-marker drop-in above for
`data-space@.service`. A drop-in on the template covers every instance.
Then, for `/srv/data`:

    systemctl daemon-reload && systemctl enable --now "data-space@$(systemd-escape --path /srv/data).timer"
    systemctl start "data-space@$(systemd-escape --path /srv/data).service"
    journalctl -u "data-space@$(systemd-escape --path /srv/data).service" -t data-space -n 1

The journal line says how full the volume is and whether it is over. To
change the threshold for one volume, make that instance's drop-in directory:

    mkdir -p "/etc/systemd/system/data-space@$(systemd-escape --path /srv/data).service.d"

and put `threshold.conf` in it:

    [Service]
    Environment=DATA_SPACE_THRESHOLD=90

then `systemctl daemon-reload`; `systemctl show -p Environment "data-space@$(systemd-escape --path /srv/data).service"` proves it took.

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
