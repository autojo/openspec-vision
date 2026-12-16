#!/usr/bin/env python3
"""Process ownership listing and reaping for the boss runtime.

Every apply exports BOSS_APPLY_TOKEN in its environment. Descendants inherit
the marker across setsid, PTY daemons and re-parenting to init, which makes the
marker a much narrower ownership proof than a process name. Legacy states
without a marker fall back to recorded supervisor/child pids and the apply's
worktree directory.

Usage:
  boss_process.py list --token TOKEN [--pids 1,2] [--worktree DIR]
                       [--token-prefix PREFIX] [--exclude-token TOKEN]...
                       [--cwd-prefix DIR] [--session-ids ID,ID]
  boss_process.py reap --token TOKEN [--grace SECONDS] ...

The helper never signals itself, its ancestors, the caller or a protected pid,
and signals a process group only when every live member of that group is
owned. A group/session shared with an unowned process is reported in
skipped_shared and its owned members are signalled individually instead.
"""

from __future__ import annotations

import argparse
import json
import os
import signal
import sys
import time


def _read_text(path: str) -> str:
    try:
        with open(path, "rb") as handle:
            return handle.read().decode("utf-8", errors="replace")
    except OSError:
        return ""


def _read_cmdline(pid: int) -> str:
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as handle:
            raw = handle.read()
    except OSError:
        return ""
    return " ".join(part.decode("utf-8", errors="replace") for part in raw.split(b"\0") if part)


def _read_environ(pid: int) -> dict[str, str]:
    try:
        with open(f"/proc/{pid}/environ", "rb") as handle:
            raw = handle.read()
    except OSError:
        return {}
    env: dict[str, str] = {}
    for item in raw.split(b"\0"):
        if b"=" not in item:
            continue
        key, value = item.split(b"=", 1)
        try:
            k = key.decode("utf-8", errors="replace")
            if k in ("BOSS_APPLY_TOKEN", "OPENCODE_SESSION_ID"):
                env[k] = value.decode("utf-8", errors="replace")
        except Exception:
            continue
    return env


def _read_cwd(pid: int) -> str:
    try:
        target = os.readlink(f"/proc/{pid}/cwd")
    except OSError:
        return ""
    if target.endswith(" (deleted)"):
        target = target[:-10]
    return target


def _ancestors(pid: int) -> set[int]:
    out: set[int] = set()
    current = pid
    seen: set[int] = set()
    while current and current not in seen:
        seen.add(current)
        out.add(current)
        stat = _read_text(f"/proc/{current}/stat")
        rparen = stat.rfind(")")
        if rparen < 0:
            break
        fields = stat[rparen + 2:].split()
        if len(fields) < 2:
            break
        try:
            current = int(fields[1])
        except ValueError:
            break
    return out


def scan() -> dict[int, dict]:
    procs: dict[int, dict] = {}
    try:
        entries = os.listdir("/proc")
    except OSError:
        entries = []
    for name in entries:
        if not name.isdigit():
            continue
        pid = int(name)
        stat = _read_text(f"/proc/{pid}/stat")
        rparen = stat.rfind(")")
        if rparen < 0:
            continue
        fields = stat[rparen + 2:].split()
        if len(fields) < 4:
            continue
        try:
            state = fields[0]
            ppid = int(fields[1])
            pgrp = int(fields[2])
            sid = int(fields[3])
        except ValueError:
            continue
        env = _read_environ(pid)
        procs[pid] = {
            "pid": pid,
            "ppid": ppid,
            "pgrp": pgrp,
            "sid": sid,
            "state": state,
            "cmd": _read_cmdline(pid),
            "cwd": _read_cwd(pid),
            "token": env.get("BOSS_APPLY_TOKEN", ""),
            "opencode_session_id": env.get("OPENCODE_SESSION_ID", ""),
        }
    return procs


def _children_map(procs: dict[int, dict]) -> dict[int, list[int]]:
    children: dict[int, list[int]] = {}
    for pid, proc in procs.items():
        children.setdefault(proc["ppid"], []).append(pid)
    return children


def _descendants(root: int, children: dict[int, list[int]]) -> set[int]:
    out: set[int] = set()
    stack = [root]
    while stack:
        current = stack.pop()
        for child in children.get(current, []):
            if child not in out:
                out.add(child)
                stack.append(child)
    return out


def _split_csv(values: list[str] | None) -> list[str]:
    out: list[str] = []
    for value in values or []:
        for item in str(value).split(","):
            item = item.strip()
            if item:
                out.append(item)
    return out


def _parse_pids(values: list[str] | None) -> list[int]:
    out: list[int] = []
    for item in _split_csv(values):
        try:
            out.append(int(item))
        except ValueError:
            continue
    return out


def _under(path: str, root: str) -> bool:
    if not path or not root:
        return False
    path = os.path.normpath(path)
    root = os.path.normpath(root)
    return path == root or path.startswith(root.rstrip("/") + "/")


def select(spec: dict) -> tuple[dict[int, dict], dict[int, str], set[int]]:
    procs = scan()
    children = _children_map(procs)
    self_pid = os.getpid()
    excluded = _ancestors(self_pid)
    for source in spec.get("exclude_pids") or []:
        try:
            excluded.add(int(source))
        except (TypeError, ValueError):
            continue

    token = str(spec.get("token") or "")
    token_prefixes = [str(p) for p in (spec.get("token_prefixes") or []) if p]
    exclude_tokens = set(spec.get("exclude_tokens") or [])
    session_ids = set(spec.get("session_ids") or [])
    worktrees = [os.path.normpath(p) for p in (spec.get("worktrees") or []) if p]
    cwd_prefixes = [os.path.normpath(p) for p in (spec.get("cwd_prefixes") or []) if p]
    recorded_pids = set(spec.get("pids") or [])
    pid_match = str(spec.get("pid_match") or "")

    owned: dict[int, str] = {}
    seeds: set[int] = set()

    for pid, proc in procs.items():
        if proc["state"] == "Z":
            continue
        reason = ""
        if token and proc["token"] == token:
            reason = "marker"
        elif any(proc["token"].startswith(prefix) for prefix in token_prefixes):
            if proc["token"] in exclude_tokens:
                continue
            reason = "marker_prefix"
        elif pid in recorded_pids:
            if pid_match == "acp":
                cmd_lower = proc["cmd"].lower()
                if not any(
                    marker in cmd_lower
                    for marker in (
                        "boss-acp",
                        "boss_acp.py",
                        "fake_acp",
                        " acp ",
                        "opencode",
                        "claude-code-acp",
                        "goose",
                        "codex",
                    )
                ) and not cmd_lower.endswith(" acp"):
                    continue
            reason = "recorded_pid"
        elif session_ids and proc["opencode_session_id"] in session_ids:
            reason = "session_env"
        else:
            for wt in worktrees:
                if _under(proc["cwd"], wt):
                    reason = "worktree_cwd"
                    break
            if not reason:
                for prefix in cwd_prefixes:
                    if _under(proc["cwd"], prefix):
                        reason = "cwd_prefix"
                        break
        if not reason:
            continue
        if proc["token"] in exclude_tokens:
            continue
        if pid in excluded:
            continue
        seeds.add(pid)
        owned[pid] = reason

    # Descendants of any owned process are owned, including children that
    # scrubbed their environment or created their own session. A descendant
    # explicitly owned by another live apply (excluded token) is left alone.
    for seed in list(seeds):
        for child in _descendants(seed, children):
            if child in excluded or child in owned:
                continue
            if procs.get(child, {}).get("state") == "Z":
                continue
            if procs.get(child, {}).get("token") in exclude_tokens:
                continue
            owned[child] = "descendant"

    # A descendant scan must not re-add a process explicitly excluded.
    for pid in list(owned):
        if pid in excluded:
            owned.pop(pid, None)
    return procs, owned, excluded


def list_owned(spec: dict) -> dict:
    procs, owned, _ = select(spec)
    rows = []
    for pid in sorted(owned):
        proc = procs[pid]
        rows.append({
            "pid": pid,
            "ppid": proc["ppid"],
            "pgrp": proc["pgrp"],
            "sid": proc["sid"],
            "cmd": proc["cmd"],
            "cwd": proc["cwd"],
            "evidence": owned[pid],
        })
    return {"owned_count": len(rows), "owned": rows, "skipped_shared": []}


def _protected_pids() -> set[int]:
    return set(_parse_pids([os.environ.get("BOSS_REAP_PROTECT_PIDS", "")]))


def _alive_pid(proc: dict | None) -> bool:
    return bool(proc) and proc.get("state") != "Z"


def reap_owned(spec: dict) -> dict:
    grace = float(spec.get("grace", 5.0))
    if grace < 0:
        grace = 0.0
    kill_wait = float(spec.get("kill_grace", min(2.0, max(0.2, grace or 0.2))))
    protected = _protected_pids()
    for pid in spec.get("protect_pids") or []:
        protected.add(int(pid))
    self_pid = os.getpid()
    try:
        reaper_pgrp = os.getpgid(0)
        reaper_sid = os.getsid(0)
    except OSError:
        reaper_pgrp = self_pid
        reaper_sid = self_pid

    procs, owned, excluded = select(spec)
    initial_pids = set(owned)
    stopped: set[int] = set()
    skipped_shared: set[int] = set()
    ever_owned: set[int] = set(owned)
    signaled_groups: set[int] = set()

    def targets(snapshot: dict[int, dict], owned_map: dict[int, str]) -> tuple[list[int], list[int]]:
        group_members: dict[int, list[int]] = {}
        session_members: dict[int, list[int]] = {}
        for pid, proc in snapshot.items():
            if _alive_pid(proc):
                group_members.setdefault(proc["pgrp"], []).append(pid)
                session_members.setdefault(proc["sid"], []).append(pid)
        group_kill: list[int] = []
        individual: list[int] = []
        for pid in sorted(owned_map):
            if pid in protected or pid in excluded:
                continue
            proc = snapshot.get(pid)
            if not _alive_pid(proc):
                continue
            pgrp = proc["pgrp"]
            sid = proc["sid"]
            members = group_members.get(pgrp, [])
            sess_members = session_members.get(sid, [])
            all_owned = bool(members) and all(m in owned_map for m in members)
            session_owned = bool(sess_members) and all(m in owned_map for m in sess_members)
            has_protected = any(m in protected for m in members)
            shared = any(m not in owned_map for m in members) or any(
                m not in owned_map for m in sess_members
            )
            # Never kill our own process group or session even if it
            # unexpectedly looks all-owned; the reaper and caller may live
            # there. Signal a group only when every member of the group and
            # its session is owned and none is protected.
            if (
                all_owned
                and session_owned
                and not has_protected
                and pgrp not in (reaper_pgrp, reaper_sid)
            ):
                if pgrp not in group_kill:
                    group_kill.append(pgrp)
            else:
                if shared:
                    skipped_shared.add(pgrp)
                individual.append(pid)
        return group_kill, individual

    def send(sig: int, group: bool, pid: int) -> bool:
        try:
            if group:
                os.killpg(pid, sig)
            else:
                os.kill(pid, sig)
            return True
        except (ProcessLookupError, PermissionError, OSError):
            return False

    deadline = time.monotonic() + grace
    # TERM phase: re-scan to catch children spawned while the tree shuts down.
    while True:
        procs, owned, _ = select(spec)
        ever_owned.update(owned)
        group_kill, individual = targets(procs, owned)
        for pg in group_kill:
            if pg not in signaled_groups:
                signaled_groups.add(pg)
                send(signal.SIGTERM, True, pg)
        for pid in individual:
            send(signal.SIGTERM, False, pid)
        if not group_kill and not individual:
            break
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        time.sleep(min(0.05, remaining))

    # Confirm what TERM achieved.
    procs, owned, _ = select(spec)
    ever_owned.update(owned)
    group_kill, individual = targets(procs, owned)
    if group_kill or individual:
        for pg in group_kill:
            send(signal.SIGKILL, True, pg)
        for pid in individual:
            send(signal.SIGKILL, False, pid)
        kill_deadline = time.monotonic() + kill_wait
        while True:
            procs, owned, _ = select(spec)
            ever_owned.update(owned)
            g, i = targets(procs, owned)
            if not g and not i:
                break
            now = time.monotonic()
            if now >= kill_deadline:
                break
            # A child may have appeared during the KILL phase.
            for pg in g:
                send(signal.SIGKILL, True, pg)
            for pid in i:
                send(signal.SIGKILL, False, pid)
            time.sleep(min(0.05, max(0.0, kill_deadline - now)))

    procs, owned, _ = select(spec)
    ever_owned.update(owned)
    survivors = []
    for pid in sorted(ever_owned):
        proc = procs.get(pid)
        if _alive_pid(proc):
            survivors.append({"pid": pid, "cmd": proc.get("cmd", ""), "evidence": owned.get(pid, "unknown")})
        elif pid not in stopped:
            stopped.add(pid)
    # Anything still owned in the final scan is a survivor as well.
    for pid, evidence in sorted(owned.items()):
        if _alive_pid(procs.get(pid)) and not any(s["pid"] == pid for s in survivors):
            survivors.append({"pid": pid, "cmd": procs[pid].get("cmd", ""), "evidence": evidence})

    return {
        "stopped": sorted(stopped),
        "survivors": survivors,
        "skipped_shared": sorted(skipped_shared),
        "owned_count": len(ever_owned),
    }


def _build_spec(args, include_grace: bool = True) -> dict:
    spec = {
        "token": args.token or "",
        "token_prefixes": list(args.token_prefix or []),
        "pid_match": args.pid_match or "",
        "exclude_tokens": _split_csv(args.exclude_token),
        "pids": _parse_pids(args.pids),
        "session_ids": _split_csv(args.session_ids),
        "worktrees": args.worktree or [],
        "cwd_prefixes": args.cwd_prefix or [],
        "exclude_pids": _parse_pids(args.exclude_pid),
    }
    if include_grace:
        spec["grace"] = args.grace
        spec["kill_grace"] = args.kill_grace if args.kill_grace is not None else min(2.0, max(0.2, args.grace or 0.2))
        spec["protect_pids"] = _parse_pids(args.protect_pid)
    return spec


def main() -> int:
    parser = argparse.ArgumentParser(description="list or reap boss apply processes")
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("list", "reap"):
        p = sub.add_parser(name)
        p.add_argument("--token", default="")
        p.add_argument("--token-prefix", action="append", default=[])
        p.add_argument("--exclude-token", action="append", default=[])
        p.add_argument("--pids", action="append", default=[])
        p.add_argument("--pid-match", default="")
        p.add_argument("--session-ids", action="append", default=[])
        p.add_argument("--worktree", action="append", default=[])
        p.add_argument("--cwd-prefix", action="append", default=[])
        p.add_argument("--exclude-pid", action="append", default=[])
        if name == "reap":
            p.add_argument("--grace", type=float, default=float(os.environ.get("BOSS_REAP_GRACE_S", "5") or 5))
            p.add_argument("--kill-grace", type=float, default=None)
            p.add_argument("--protect-pid", action="append", default=[])
    args = parser.parse_args()
    if args.command == "list":
        print(json.dumps(list_owned(_build_spec(args, include_grace=False)), separators=(",", ":")))
        return 0
    result = reap_owned(_build_spec(args, include_grace=True))
    print(json.dumps(result, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
