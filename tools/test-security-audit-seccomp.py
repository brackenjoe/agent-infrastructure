#!/usr/bin/python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Joe Fernandez
"""Offline test of tools/security-audit-seccomp.py.

    /usr/bin/python3 -I tools/test-security-audit-seccomp.py

Exit 0 all passed, 1 any failed. Three parts:

  verdicts  the builder's own run_filter over a table of (syscall, args) -> verdict covering every rule, and a sweep of the
            low syscall numbers. The table holds its own numbers, not the module's constants.
  drift     the filter is modelled on the bench jail's filter. Where the jail's source is present it is parsed, never
            imported or run: its constant tables are compared by value, build_filter and run_filter by syntax tree (docstrings
            and comments left out). A difference fails unless ALLOWED_DIFFERENCES names it with a reason. Where the jail's tree
            is absent, as in a published copy of tools/, the comparison is skipped and says so.
  shim      main(): the filter lands in the named descriptor, the token after --seccomp alone is replaced, the core limit is
            (1, 1), or stays (0, 0) under a hard limit of 0, the starter's session keyring is left behind, and every bad call
            exits 125.
"""
import ast
import importlib.util
import os
import re
import resource
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
SHIM = os.path.join(ROOT, "tools", "security-audit-seccomp.py")
# The jail's source, opened by the drift part only. Its tree is not in a published copy, where the comparison is skipped.
JAIL_DIR = os.path.join(ROOT, "work", "lab-partner")
JAIL = os.path.join(JAIL_DIR, "listener", "lpl", "jailshim.py")

# Name -> the reason this copy differs from the jail's on purpose. An entry that no longer differs fails too.
ALLOWED_DIFFERENCES: dict[str, str] = {}

TABLES = ("SYSCALLS", "DENY", "AF_ALLOWED", "INET_FAMILIES", "INET_TYPES", "INET_PROTOS", "IOCTL_DENY", "CLONE_NS_FLAGS",
          "CLONE_NEWTIME", "F_SETLEASE", "AF_NETLINK", "NETLINK_ROUTE", "AUDIT_ARCH_X86_64", "X32_BIT", "EPERM", "ENOSYS",
          "EAFNOSUPPORT", "EPROTONOSUPPORT", "SECCOMP_RET_KILL_PROCESS", "SECCOMP_RET_ERRNO", "SECCOMP_RET_ALLOW", "OFF_NR",
          "OFF_ARCH", "OFF_ARG0", "OFF_ARG1", "OFF_ARG2", "LD_W_ABS", "JEQ_K", "JSET_K", "RET_K", "AND_K")
FUNCTIONS = ("build_filter", "run_filter")

passed = failed = 0


def check(name, ok, detail=""):
    global passed, failed
    if ok:
        passed += 1
    else:
        failed += 1
        print(f"FAIL  {name}  {detail}")


# ------------------------------------------------------------------ verdicts
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("audit_seccomp", SHIM)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
PROG = mod.build_filter()

X86_64, I386, AARCH64 = 0xC000003E, 0x40000003, 0xC00000B7
ALLOW, KILL = 0x7FFF0000, 0x80000000
EPERM, ENOSYS, NOFAM, NOPROTO = 0x00050001, 0x00050026, 0x00050061, 0x0005005D

DENIED = {"keyctl": 250, "add_key": 248, "request_key": 249, "io_uring_setup": 425, "io_uring_enter": 426,
          "io_uring_register": 427, "bpf": 321, "perf_event_open": 298, "userfaultfd": 323, "kexec_load": 246,
          "kexec_file_load": 320, "open_by_handle_at": 304, "process_vm_readv": 310, "process_vm_writev": 311,
          "ptrace": 101, "pidfd_getfd": 438, "kcmp": 312, "name_to_handle_at": 303}
CLONE, UNSHARE, SETNS, CLONE3, SOCKET, PAIR, IOCTL, FCNTL = 56, 272, 308, 435, 41, 53, 16, 72
NS = {"NEWNS": 0x00020000, "NEWCGROUP": 0x02000000, "NEWUTS": 0x04000000, "NEWIPC": 0x08000000, "NEWUSER": 0x10000000,
      "NEWPID": 0x20000000, "NEWNET": 0x40000000}

table = []                              # (name, nr, args, verdict)
for name, nr in DENIED.items():
    table.append((name, nr, (), EPERM))
    table.append((name + " with args", nr, (1, 2, 3, 4, 5, 6), EPERM))
table += [("setns", SETNS, (3, 0), EPERM), ("clone3", CLONE3, (0, 0), ENOSYS), ("clone3 with args", CLONE3, (1, 88), ENOSYS)]
for name, flag in NS.items():
    table.append(("clone " + name, CLONE, (flag | 17,), EPERM))
    table.append(("unshare " + name, UNSHARE, (flag,), EPERM))
table += [
    ("unshare NEWTIME", UNSHARE, (0x80,), EPERM),
    ("clone exit-signal bit 0x80", CLONE, (0x80,), ALLOW),
    ("clone thread flags", CLONE, (0x003D0F00,), ALLOW),
    ("clone vfork", CLONE, (0x4111,), ALLOW),
    ("unshare FILES", UNSHARE, (0x400,), ALLOW),
    ("unshare FS", UNSHARE, (0x200,), ALLOW),
]
for dom in range(0, 64):
    if dom not in (1, 2, 10, 16):
        table.append((f"socket domain {dom}", SOCKET, (dom, 1, 0), NOFAM))
    table.append((f"socketpair domain {dom}", PAIR, (dom, 1, 0), ALLOW if dom == 1 else NOFAM))
table += [("socket AF_UNIX", SOCKET, (1, 1, 0), ALLOW), ("socket AF_UNIX seqpacket", SOCKET, (1, 5, 0), ALLOW),
          ("netlink route", SOCKET, (16, 3, 0), ALLOW)]
table += [(f"netlink protocol {p}", SOCKET, (16, 3, p), NOPROTO) for p in range(1, 24)]
for fam in (2, 10):
    for typ in (1, 2):
        for extra in (0, 0o4000, 0o2000000):
            table.append((f"inet {fam} type {typ} flags {extra:o}", SOCKET, (fam, typ | extra, 0), ALLOW))
        table += [(f"inet {fam} type {typ} proto {p}", SOCKET, (fam, typ, p), ALLOW) for p in (0, 6, 17, 1, 58)]
        table += [(f"inet {fam} type {typ} proto {p}", SOCKET, (fam, typ, p), NOPROTO) for p in (2, 33, 132, 136, 255, 262)]
    table += [(f"inet {fam} type {t}", SOCKET, (fam, t, 0), NOPROTO) for t in (0, 3, 4, 5, 6, 10)]
for req in (0x5423, 0x8982, 0x8983, 0x8940, 0x8941, 0x89A0, 0x89A1):
    table.append((f"ioctl {req:#x}", IOCTL, (0, req), EPERM))
    table.append((f"ioctl {req:#x} high bits", IOCTL, (0, req | 1 << 32), EPERM))
table += [(f"ioctl {req:#x}", IOCTL, (0, req), ALLOW) for req in (0x5401, 0x5413, 0x541B, 0x8912, 0x8933, 0x5421)]
table += [("fcntl F_SETLEASE", FCNTL, (3, 1024, 0), EPERM), ("fcntl F_GETLEASE", FCNTL, (3, 1025), ALLOW),
          ("fcntl F_SETFL", FCNTL, (3, 4, 0), ALLOW)]
table += [("x32 getpid", 0x40000000 | 39, (), EPERM), ("x32 socket", 0x40000000 | SOCKET, (1, 1, 0), EPERM),
          ("getpid", 39, (), ALLOW), ("execve", 59, (), ALLOW), ("pidfd_open", 434, (), ALLOW), ("seccomp", 317, (), ALLOW)]

for name, nr, args, want in table:
    got = mod.run_filter(PROG, X86_64, nr, args)
    check(name, got == want, f"got {got:#010x}, want {want:#010x}")
for arch in (I386, AARCH64, 0):
    got = mod.run_filter(PROG, arch, 39)
    check(f"arch {arch:#x}", got == KILL, f"got {got:#010x}, want kill")

# Every other number with zero arguments is allowed (socket and socketpair of domain 0 are not).
want_sweep = {nr: EPERM for nr in DENIED.values()}
want_sweep.update({SETNS: EPERM, CLONE3: ENOSYS, SOCKET: NOFAM, PAIR: NOFAM})
got_sweep = {nr: v for nr in range(1024) if (v := mod.run_filter(PROG, X86_64, nr)) != ALLOW}
check("sweep of syscalls 0-1023", got_sweep == want_sweep, f"differs at {sorted(set(got_sweep.items()) ^ set(want_sweep.items()))}")

header = "/usr/include/x86_64-linux-gnu/asm/unistd_64.h"
if os.path.exists(header):
    with open(header) as f:
        nrs = dict(re.findall(r"#define __NR_(\w+) (\d+)", f.read()))
    for name, nr in sorted(mod.SYSCALLS.items()):
        check(f"header number of {name}", nrs.get(name) == str(nr), f"header {nrs.get(name)}, table {nr}")
else:
    print(f"SKIP  syscall numbers against the header: {header} is absent")


# ------------------------------------------------------------------ drift
def value(node, names):
    """The value of a constant expression: literals, tuples, dicts, names already read, `|` and `+`."""
    if isinstance(node, ast.BinOp) and isinstance(node.op, (ast.BitOr, ast.Add)):
        a, b = value(node.left, names), value(node.right, names)
        return a | b if isinstance(node.op, ast.BitOr) else a + b
    if isinstance(node, ast.Name):
        return names[node.id]
    if isinstance(node, ast.Tuple):
        return tuple(value(e, names) for e in node.elts)
    return ast.literal_eval(node)


def read(path):
    """(constants, function syntax trees) of a Python file, parsed and never run."""
    with open(path) as f:
        tree = ast.parse(f.read())
    consts, funcs = {}, {}
    for node in tree.body:
        if isinstance(node, (ast.Assign, ast.AnnAssign)) and node.value is not None:
            target = node.targets[0] if isinstance(node, ast.Assign) else node.target
            pairs = [(target, node.value)]
            if isinstance(target, ast.Tuple) and isinstance(node.value, ast.Tuple):
                pairs = list(zip(target.elts, node.value.elts))
            for t, v in pairs:
                if isinstance(t, ast.Name) and t.id in TABLES:
                    consts[t.id] = value(v, consts)
        elif isinstance(node, ast.FunctionDef) and node.name in FUNCTIONS:
            body = node.body
            if body and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant):
                node.body = body[1:]
            funcs[node.name] = ast.dump(node)
    return consts, funcs


if not os.path.isdir(JAIL_DIR):
    print("SKIP  drift against the bench jail's filter: its source is not in this tree")
else:
    try:
        ours, theirs = read(SHIM), read(JAIL)
    except (OSError, SyntaxError, KeyError, ValueError) as e:
        check("drift: both files parse", False, f"{type(e).__name__}: {e}")
    else:
        for kind, names, a, b in (("table", TABLES, ours[0], theirs[0]), ("function", FUNCTIONS, ours[1], theirs[1])):
            for name in names:
                if name not in a or name not in b:
                    check(f"drift {kind} {name}", False, f"not found in {'this copy' if name not in a else 'the jail'}")
                    continue
                same = a[name] == b[name]
                detail = "differs"
                if not same and kind == "table":
                    detail = f"here {a[name]!r}, jail {b[name]!r}"
                if name in ALLOWED_DIFFERENCES:
                    check(f"drift {kind} {name}", not same, "listed in ALLOWED_DIFFERENCES but no longer differs")
                    if not same:
                        print(f"note  {name} differs from the jail's: {ALLOWED_DIFFERENCES[name]}")
                else:
                    check(f"drift {kind} {name}", same, detail)
        for name in sorted(set(ALLOWED_DIFFERENCES) - set(TABLES) - set(FUNCTIONS)):
            check(f"ALLOWED_DIFFERENCES {name}", False, "names nothing that is compared")


# ------------------------------------------------------------------ shim
TOKEN = "@SECCOMP_FD@"
INNER = r'''
import ctypes, os, resource, sys
fd = int(sys.argv[2])
data = b""
while chunk := os.read(fd, 65536):
    data += chunk
print(data.hex())
print(resource.getrlimit(resource.RLIMIT_CORE))
print(sys.argv[3])
print(sys.argv[4] in open("/proc/keys").read())
'''
# A starter holding a possessor-only key, so /proc/keys shows it only to whoever holds that session keyring.
STARTER = r'''
import ctypes, os, sys
libc = ctypes.CDLL(None, use_errno=True)
libc.syscall.restype = ctypes.c_long
def sc(*a):
    r = libc.syscall(*[ctypes.c_long(x) if isinstance(x, int) else x for x in a])
    if r < 0:
        sys.exit(3)
    return r
sc(250, 1, 0)
sc(250, 5, sc(248, b"user", sys.argv[1].encode(), b"x", 1, -3), 0x3f000000)
if sys.argv[1] not in open("/proc/keys").read():
    sys.exit(3)
os.execv(sys.argv[2], sys.argv[2:])
'''
PY = "/usr/bin/python3"


def shim(*args):
    return subprocess.run([PY, "-I", SHIM, *args], capture_output=True, text=True, timeout=30)


key = f"sa-test-{os.getpid()}"
r = subprocess.run([PY, "-I", "-c", STARTER, key, PY, "-I", SHIM, "--", PY, "-I", "-c", INNER, "--seccomp", TOKEN, TOKEN, key],
                   capture_output=True, text=True, timeout=30)
out = r.stdout.split("\n")
check("shim runs the command", r.returncode == 0 and len(out) >= 4, f"rc={r.returncode} {r.stderr.strip()}")
if r.returncode == 0 and len(out) >= 4:
    check("shim: the descriptor holds the filter", out[0] == PROG.hex())
    core = "(0, 0)" if resource.getrlimit(resource.RLIMIT_CORE)[1] == 0 else "(1, 1)"
    check(f"shim: core limit {core}", out[1] == core, out[1])
    check("shim: a later token is left alone", out[2] == TOKEN, out[2])
    check("shim: the starter's session keyring is left", out[3] == "False", out[3])
# A caller whose hard core limit is already 0: the shim starts the command and leaves the limit.
r = subprocess.run([PY, "-I", SHIM, "--", PY, "-I", "-c", "import resource; print(resource.getrlimit(resource.RLIMIT_CORE))",
                    "--seccomp", TOKEN], capture_output=True, text=True, timeout=30,
                   preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_CORE, (0, 0)))
check("shim: a hard core limit of 0 starts and stays", r.returncode == 0 and r.stdout.strip() == "(0, 0)",
      f"rc={r.returncode} out={r.stdout!r} err={r.stderr!r}")
for name, args in (("no arguments", ()), ("no --", ("/usr/bin/echo", "--seccomp", TOKEN)),
                   ("no --seccomp", ("--", "/usr/bin/echo", TOKEN)), ("--seccomp last", ("--", "/usr/bin/echo", "--seccomp")),
                   ("first --seccomp without the token", ("--", "/usr/bin/echo", "--seccomp", "7", "--seccomp", TOKEN)),
                   ("command not found", ("--", "/nonexistent/cmd", "--seccomp", TOKEN))):
    r = shim(*args)
    check(f"shim exits 125: {name}", r.returncode == 125 and r.stdout == "" and r.stderr.startswith("security-audit-seccomp: "),
          f"rc={r.returncode} out={r.stdout!r} err={r.stderr!r}")

print(f"{passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
