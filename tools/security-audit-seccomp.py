#!/usr/bin/python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Joe Fernandez
"""The seccomp filter and the exec shim security-audit-sandbox.sh starts bwrap through (since 2026-12-30).

Two holes, both namespaces cannot close: a sandbox holds the SESSION KEYRING of whatever starts it (keyctl and add_key work, and
the key shows in the host's /proc/keys), and socket(AF_VSOCK) works in a sandbox with no network (vsock is not namespaced).

This file is both halves, stdlib only:

  build_filter(...)  the classic-BPF program (a deny list, default allow) as bytes, an assembler of `struct sock_filter`
                     records (man 2 seccomp; linux/seccomp.h, linux/audit.h, linux/filter.h).
  main()             the shim, run as `/usr/bin/python3 -I security-audit-seccomp.py -- <command ... --seccomp @SECCOMP_FD@ ...>`:
                     (1) joins a NEW anonymous session keyring (keyctl(KEYCTL_JOIN_SESSION_KEYRING, NULL)), so nothing of the
                     starter's is attached; (2) writes the filter to a memfd and replaces the token after the command's first
                     --seccomp with that descriptor's number; (3) execs the command. Any failure exits 125 before anything runs
                     (fail closed). A later element equal to the token (the sandboxed command's own argument) is left alone.

The filter is modelled on the bench jail's filter, copied rather than imported: the two may differ on purpose, and where the
jail's source is present tools/test-security-audit-seccomp.py fails on a difference nobody decided.

The filter, for x86_64 only (a different arch is killed; the x32 ABI, syscall numbers with bit 0x40000000, gets EPERM):
  EPERM for DENY (below; with pidfd_getfd, kcmp and name_to_handle_at in it, no descriptor of another process is taken or
  compared and no file handle is made); socket(domain)
  EAFNOSUPPORT unless AF_UNIX, AF_INET, AF_INET6 or AF_NETLINK; socketpair(domain)
  EAFNOSUPPORT unless AF_UNIX; socket(AF_NETLINK) EPROTONOSUPPORT unless NETLINK_ROUTE; socket(AF_INET or AF_INET6)
  EPROTONOSUPPORT unless the type (arg 1 & 0xf) is SOCK_STREAM or SOCK_DGRAM and the protocol is 0, TCP, UDP, ICMP or ICMPv6;
  ioctl(TIOCSETD, SIOCGIFVLAN, SIOCSIFVLAN, SIOCGIFBR, SIOCSIFBR, SIOCBRADDBR, SIOCBRDELBR) EPERM (they autoload modules);
  fcntl(F_SETLEASE) EPERM (a lease stalls another process's open of the file). The shim also sets RLIMIT_CORE to (1, 1): with a
  piped core_pattern the kernel skips the helper (the host's crash handler, run as root outside) when the limit is exactly 1.
  A caller whose hard limit is already 0 keeps 0: it cannot be raised without privilege (see main).

No process under the filter makes or enters a namespace, as in Docker's default profile: clone is EPERM when its flags (args[0])
hold CLONE_NEWNS, NEWCGROUP, NEWUTS, NEWIPC, NEWUSER, NEWPID or NEWNET; unshare is EPERM when they hold one of those or
CLONE_NEWTIME (in clone, 0x80 is a bit of the exit signal and is not tested); setns is EPERM; clone3 is ENOSYS whatever its
arguments, since its flags lie behind a pointer the filter cannot read, and libc falls back to clone on that answer. bwrap
loads the filter after it has made the sandbox's own namespaces.
"""
import resource
import ctypes
import os
import struct
import sys

SECCOMP_FD_TOKEN = "@SECCOMP_FD@"     # the argv element the shim replaces with the memfd's number

# x86_64 syscall numbers: arch/x86/entry/syscalls/syscall_64.tbl of the Linux kernel (also asm/unistd_64.h).
# tools/test-security-audit-seccomp.py compares every entry with /usr/include/x86_64-linux-gnu/asm/unistd_64.h when the header is present.
SYSCALLS = {
    "ptrace": 101, "ioctl": 16, "socket": 41, "socketpair": 53, "fcntl": 72, "kexec_load": 246, "add_key": 248, "request_key": 249, "keyctl": 250,
    "perf_event_open": 298, "name_to_handle_at": 303, "open_by_handle_at": 304, "kcmp": 312, "pidfd_getfd": 438, "process_vm_readv": 310, "process_vm_writev": 311,
    "kexec_file_load": 320, "bpf": 321, "userfaultfd": 323,
    "clone": 56, "unshare": 272, "setns": 308, "clone3": 435,
    "io_uring_setup": 425, "io_uring_enter": 426, "io_uring_register": 427,
}
# denied with EPERM, in this order (the order of the program)
DENY = ("keyctl", "add_key", "request_key", "io_uring_setup", "io_uring_enter", "io_uring_register", "bpf",
        "perf_event_open", "userfaultfd", "kexec_load", "kexec_file_load", "open_by_handle_at", "process_vm_readv",
        "process_vm_writev", "ptrace", "pidfd_getfd", "kcmp", "name_to_handle_at")
AF_ALLOWED = (1, 2, 10, 16)         # AF_UNIX, AF_INET, AF_INET6, AF_NETLINK

AUDIT_ARCH_X86_64 = 0xC000003E      # EM_X86_64 | __AUDIT_ARCH_64BIT | __AUDIT_ARCH_LE
X32_BIT = 0x40000000
EPERM, ENOSYS, EAFNOSUPPORT, EPROTONOSUPPORT = 1, 38, 97, 93
# CLONE_NEWNS, NEWCGROUP, NEWUTS, NEWIPC, NEWUSER, NEWPID, NEWNET (linux/sched.h); CLONE_NEWTIME is unshare's alone
CLONE_NS_FLAGS = 0x00020000 | 0x02000000 | 0x04000000 | 0x08000000 | 0x10000000 | 0x20000000 | 0x40000000
CLONE_NEWTIME = 0x80
F_SETLEASE = 1024
# ioctl requests that autoload a line discipline or a vlan or bridge module (hostile round 15): TIOCSETD, SIOCGIFVLAN, SIOCSIFVLAN,
# SIOCGIFBR, SIOCSIFBR, SIOCBRADDBR, SIOCBRDELBR
IOCTL_DENY = (0x5423, 0x8982, 0x8983, 0x8940, 0x8941, 0x89A0, 0x89A1)
INET_FAMILIES = (2, 10)             # AF_INET, AF_INET6
AF_NETLINK, NETLINK_ROUTE = 16, 0
INET_TYPES = (1, 2)                 # SOCK_STREAM, SOCK_DGRAM (after & 0xf)
INET_PROTOS = (0, 6, 17, 1, 58)     # default, TCP, UDP, ICMP, ICMPv6
SECCOMP_RET_KILL_PROCESS = 0x80000000
SECCOMP_RET_ERRNO = 0x00050000
SECCOMP_RET_ALLOW = 0x7FFF0000
# seccomp_data: int nr (0), u32 arch (4), u64 instruction_pointer (8), u64 args[6] (16 + 8 * i)
OFF_NR, OFF_ARCH, OFF_ARG0 = 0, 4, 16
OFF_ARG1, OFF_ARG2 = OFF_ARG0 + 8, OFF_ARG0 + 16
# classic BPF opcodes: BPF_LD|BPF_W|BPF_ABS, BPF_JMP|BPF_JEQ|BPF_K, BPF_JMP|BPF_JSET|BPF_K, BPF_RET|BPF_K, BPF_ALU|BPF_AND|BPF_K
LD_W_ABS, JEQ_K, JSET_K, RET_K, AND_K = 0x20, 0x15, 0x45, 0x06, 0x54
KEYCTL, KEYCTL_JOIN_SESSION_KEYRING = 250, 1


def build_filter(table: dict[str, int] | None = None, deny: tuple[str, ...] = DENY,
                 families: tuple[int, ...] = AF_ALLOWED) -> bytes:
    """The program as `struct sock_filter` records (u16 code, u8 jt, u8 jf, u32 k), little endian, 8 bytes each."""
    table = SYSCALLS if table is None else table
    ins: list = []                      # (code, jt, jf, k); jt and jf are label names (str) or ints
    labels: dict[str, int] = {}

    def emit(code, jt, jf, k):
        ins.append((code, jt, jf, k))

    def label(name):
        labels[name] = len(ins)

    emit(LD_W_ABS, 0, 0, OFF_ARCH)
    emit(JEQ_K, 1, 0, AUDIT_ARCH_X86_64)
    emit(RET_K, 0, 0, SECCOMP_RET_KILL_PROCESS)
    emit(LD_W_ABS, 0, 0, OFF_NR)
    emit(JSET_K, "eperm", 0, X32_BIT)
    for name in deny:
        emit(JEQ_K, "eperm", 0, table[name])
    emit(JEQ_K, "eperm", 0, table["setns"])         # namespaces: none is entered, and none is made (the three below)
    emit(JEQ_K, "clone3", 0, table["clone3"])
    emit(JEQ_K, "clone", 0, table["clone"])
    emit(JEQ_K, "unshare", 0, table["unshare"])
    emit(JEQ_K, "sock", 0, table["socket"])
    emit(JEQ_K, "pair", 0, table["socketpair"])
    emit(JEQ_K, "ioctl", 0, table["ioctl"])
    emit(JEQ_K, "fcntl", "allow", table["fcntl"])
    label("clone")                      # clone: the flags are args[0] (the low half); a namespace flag is EPERM
    emit(LD_W_ABS, 0, 0, OFF_ARG0)
    emit(JSET_K, "eperm", "allow", CLONE_NS_FLAGS)
    label("unshare")                    # unshare: the same, and CLONE_NEWTIME
    emit(LD_W_ABS, 0, 0, OFF_ARG0)
    emit(JSET_K, "eperm", "allow", CLONE_NS_FLAGS | CLONE_NEWTIME)
    label("clone3")                     # clone3: ENOSYS, so libc uses clone, whose flags are tested above
    emit(RET_K, 0, 0, SECCOMP_RET_ERRNO | ENOSYS)
    label("pair")                       # socketpair: only AF_UNIX
    emit(LD_W_ABS, 0, 0, OFF_ARG0)
    emit(JEQ_K, "allow", 0, 1)
    emit(RET_K, 0, 0, SECCOMP_RET_ERRNO | EAFNOSUPPORT)
    label("fcntl")                      # fcntl: the command is args[1]; F_SETLEASE is EPERM
    emit(LD_W_ABS, 0, 0, OFF_ARG1)
    emit(JEQ_K, "eperm", "allow", F_SETLEASE)
    label("ioctl")                      # ioctl: the request is the low half of args[1]; a few autoload a module and are EPERM
    emit(LD_W_ABS, 0, 0, OFF_ARG1)
    for req in IOCTL_DENY[:-1]:
        emit(JEQ_K, "eperm", 0, req)
    emit(JEQ_K, "eperm", "allow", IOCTL_DENY[-1])
    label("sock")
    emit(LD_W_ABS, 0, 0, OFF_ARG0)      # socket: the domain, an int, the low half of args[0] (little endian)
    for fam in families:
        emit(JEQ_K, "nl" if fam == AF_NETLINK else "inet" if fam in INET_FAMILIES else "allow", 0, fam)
    emit(RET_K, 0, 0, SECCOMP_RET_ERRNO | EAFNOSUPPORT)
    label("nl")                         # netlink: the protocol (args[2]) NETLINK_ROUTE only
    emit(LD_W_ABS, 0, 0, OFF_ARG2)
    emit(JEQ_K, "allow", 0, NETLINK_ROUTE)
    emit(RET_K, 0, 0, SECCOMP_RET_ERRNO | EPROTONOSUPPORT)
    label("inet")                       # inet: the type (args[1] & 0xf) stream or datagram, and a protocol of the short list
    emit(LD_W_ABS, 0, 0, OFF_ARG1)
    emit(AND_K, 0, 0, 0xF)
    emit(JEQ_K, "inetp", 0, INET_TYPES[0])
    emit(JEQ_K, "inetp", 0, INET_TYPES[1])
    emit(RET_K, 0, 0, SECCOMP_RET_ERRNO | EPROTONOSUPPORT)
    label("inetp")
    emit(LD_W_ABS, 0, 0, OFF_ARG2)
    for pr in INET_PROTOS:
        emit(JEQ_K, "allow", 0, pr)
    emit(RET_K, 0, 0, SECCOMP_RET_ERRNO | EPROTONOSUPPORT)
    label("eperm")
    emit(RET_K, 0, 0, SECCOMP_RET_ERRNO | EPERM)
    label("allow")
    emit(RET_K, 0, 0, SECCOMP_RET_ALLOW)
    out = bytearray()
    for i, (code, jt, jf, k) in enumerate(ins):
        def rel(x):
            if isinstance(x, str):
                x = labels[x] - (i + 1)
            if not 0 <= x <= 255:
                raise ValueError("a BPF jump is out of range")
            return x
        out += struct.pack("<HBBI", code, rel(jt), rel(jf), k)
    return bytes(out)


def run_filter(prog: bytes, arch: int, nr: int, args: tuple = ()) -> int:
    """A pure-Python interpreter of the subset build_filter uses: the action (`ret` value) for one syscall."""
    ins = [struct.unpack_from("<HBBI", prog, o) for o in range(0, len(prog), 8)]
    data = {OFF_NR: nr & 0xFFFFFFFF, OFF_ARCH: arch}
    for i, a in enumerate(tuple(args) + (0,) * (6 - len(args))):
        data[OFF_ARG0 + 8 * i] = a & 0xFFFFFFFF
        data[OFF_ARG0 + 8 * i + 4] = (a >> 32) & 0xFFFFFFFF
    acc, pc = 0, 0
    while True:
        code, jt, jf, k = ins[pc]
        pc += 1
        if code == LD_W_ABS:
            acc = data[k]
        elif code == JEQ_K:
            pc += jt if acc == k else jf
        elif code == AND_K:
            acc &= k
        elif code == JSET_K:
            pc += jt if acc & k else jf
        elif code == RET_K:
            return k
        else:
            raise ValueError(f"unknown opcode {code:#x}")


def _die(msg: str) -> "None":
    sys.stderr.write(f"security-audit-seccomp: {msg}\n")
    os._exit(125)


def main(argv: list[str]) -> None:
    cmd = argv[1:]
    at = cmd.index("--seccomp") + 1 if "--seccomp" in cmd else len(cmd)
    if argv[:1] != ["--"] or at >= len(cmd) or cmd[at] != SECCOMP_FD_TOKEN:
        _die("usage: security-audit-seccomp.py -- <command with --seccomp " + SECCOMP_FD_TOKEN + ">")
    try:
        if os.uname().machine != "x86_64":
            _die("the seccomp filter is for x86_64 only")
        libc = ctypes.CDLL(None, use_errno=True)
        libc.syscall.restype = ctypes.c_long
        r = libc.syscall(ctypes.c_long(KEYCTL), ctypes.c_ulong(KEYCTL_JOIN_SESSION_KEYRING), ctypes.c_ulong(0))
        if r < 0:
            _die(f"joining a new session keyring failed: {os.strerror(ctypes.get_errno())}")
        # A piped core_pattern: the kernel skips the helper at a limit of exactly 1. A hard limit of 0 cannot be raised without
        # privilege, and is no reason not to start: with a file core_pattern (plain "core") 0 writes nothing, which is as strict.
        # With a piped one the kernel does NOT skip the helper at 0, so under such a caller a crash inside reaches the host's
        # crash handler.
        if resource.getrlimit(resource.RLIMIT_CORE)[1] != 0:
            resource.setrlimit(resource.RLIMIT_CORE, (1, 1))
        fd = os.memfd_create("audit-seccomp", 0)
        prog = build_filter()
        if os.write(fd, prog) != len(prog):
            _die("the filter could not be written")
        os.lseek(fd, 0, os.SEEK_SET)
        os.set_inheritable(fd, True)
        cmd[at] = str(fd)
    except Exception as e:           # nothing runs without the filter and the new keyring
        _die(f"{type(e).__name__}: {e}")
    try:
        os.execvp(cmd[0], cmd)
    except OSError as e:
        _die(f"cannot run {cmd[0]}: {e.strerror}")


if __name__ == "__main__":
    main(sys.argv[1:])
