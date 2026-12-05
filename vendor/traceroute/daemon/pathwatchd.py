#!/usr/bin/env python3
"""pathwatchd — the Pathwatch probe daemon.

Two engines behind the same state.json contract. Tier 0: probing
with the tools every Arch/Omarchy install already has — `tracepath`
(path discovery, unprivileged UDP) and `ping` (endpoint
latency/loss/jitter). Tier 1: Trippy JSON reports with real
per-hop loss and RTT distribution, used per target whenever Trippy
is installed, version-supported, and capability-verified; any Tier 1
failure degrades that target to Tier 0 for the cycle. Endpoint
latency/loss always comes from ping (and the Tier 0.5 TCP connect
check) on both engines — Trippy destination data is used only for
forward-loss confirmation, never silently re-meaning endpoint fields.

Design rules:
  * Latency is judged per SEGMENT (hop RTT minus previous responding hop),
    never on cumulative RTT.
  * Loss only counts when it carries forward to the endpoint. Tier 0 has no
    true per-hop loss, so intermediate hops are never painted red for loss;
    a hop silent across 3 discovery rounds while later hops respond is
    marked "silent" (ICMP-filtered), a muted state that never colors a path.
  * State escalation is flap-damped: a worse state must appear in 2
    consecutive cycles before it is published; recovery publishes at once.

Config lives in ~/.config/omarchy/pathwatch/config.json (XDG config dir),
written by the panel's Settings view through the daemon's --apply-config
mode and re-read by the daemon every cycle (no restart needed). If
missing, the daemon writes the defaults. Max 10 targets. (older versions kept the
config in the state dir; a state-dir config.json is migrated on sight.)

State dir: $PATHWATCH_STATE_DIR, else $XDG_STATE_HOME/omarchy/pathwatch,
else ~/.local/state/omarchy/pathwatch.

Test hook: if <state-dir>/fake.json exists, its top-level fields override
the emitted snapshot (the test hook).
"""

import argparse
import errno
import fcntl
import ipaddress
import json
import math
import os
import re
import shutil
import socket
import queue
import subprocess
import sys
import threading
import time
from collections import deque
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime

SCHEMA_VERSION = 2
MAX_TARGETS = 10

DEFAULT_CONFIG = {
    "version": 1,
    "cycle_seconds": 60,
    "ping_count": 10,
    "ping_timeout_s": 2,
    "tracepath_every_cycles": 5,
    "max_ttl": 30,
    "history_cycles": 120,
    "trippy_report_cycles": 10,
    "thresholds": {
        "segment_warn_ms": 25.0,
        "segment_crit_ms": 100.0,
        "loss_warn_pct": 5.0,
        "loss_crit_pct": 10.0,
        "endpoint_warn_ms": 100.0,
        "endpoint_crit_ms": 250.0,
    },
    "targets": [
        {"id": "gateway", "name": "Gateway", "host": "auto", "enabled": True},
        {"id": "cloudflare", "name": "Cloudflare", "host": "1.1.1.1", "enabled": True},
        {"id": "google", "name": "Google DNS", "host": "8.8.8.8", "enabled": True},
        {"id": "quad9", "name": "Quad9", "host": "9.9.9.9", "enabled": True},
    ],
}

STATE_RANK = {"ok": 0, "warn": 1, "crit": 2, "down": 3, "unknown": -1}


def state_dir():
    override = os.environ.get("PATHWATCH_STATE_DIR")
    if override:
        return override
    xdg = os.environ.get("XDG_STATE_HOME") or os.path.join(
        os.path.expanduser("~"), ".local", "state"
    )
    return os.path.join(xdg, "omarchy", "pathwatch")


def config_dir():
    override = os.environ.get("PATHWATCH_CONFIG_DIR")
    if override:
        return override
    xdg = os.environ.get("XDG_CONFIG_HOME") or os.path.join(
        os.path.expanduser("~"), ".config"
    )
    return os.path.join(xdg, "omarchy", "pathwatch")


def config_path():
    return os.path.join(config_dir(), "config.json")


def now_iso():
    return datetime.now().astimezone().isoformat(timespec="seconds")


def clamp(value, lo, hi):
    return max(lo, min(hi, value))


def _finite(value):
    """True for real, finite numbers (bools excluded). Config values
    like 1e999 parse to inf and must be rejected BEFORE int()/float()
    conversion — int(inf) raises OverflowError."""
    return (
        isinstance(value, (int, float))
        and not isinstance(value, bool)
        and math.isfinite(value)
    )


# A dedicated resolver pool that is NEVER joined: getaddrinfo has no
# timeout parameter, so a wedged resolver thread is simply abandoned
# rather than waited on: a `with ThreadPoolExecutor` would block on
# shutdown for exactly that thread and freeze a whole cycle.
_RESOLVER_POOL = ThreadPoolExecutor(max_workers=2)


def _getaddrinfo_bounded(host, port, timeout_s, **kwargs):
    """socket.getaddrinfo with a wall-clock bound. Raises on timeout
    or resolver error; the underlying thread is left to die on its
    own and never blocks the caller again."""
    future = _RESOLVER_POOL.submit(socket.getaddrinfo, host, port, **kwargs)
    return future.result(timeout=timeout_s)


def resolve_ip(host):
    """Best-effort numeric IP for a config host: literals pass through,
    hostnames resolve once (callers cache). None when unresolvable."""
    if not host or host == "auto":
        return None
    try:
        return str(ipaddress.ip_address(host))
    except ValueError:
        pass
    try:
        infos = _getaddrinfo_bounded(host, None, 3.0)
    except Exception:
        return None
    for info in infos:
        if info and info[4]:
            return str(info[4][0])
    return None


def slugify(text, fallback):
    slug = re.sub(r"[^a-z0-9]+", "-", str(text).lower()).strip("-")
    return slug or fallback


# ---------------------------------------------------------------- config

def normalize_config(raw, _sources=None):
    """Merge user config over defaults and clamp everything sane.

    When _sources is a list, it is filled with the raw index of
    each kept target, parallel to the returned cfg["targets"] —
    the raw-to-normalized correspondence apply_config needs to
    restore unknown per-target fields from the RIGHT raw entry."""
    cfg = json.loads(json.dumps(DEFAULT_CONFIG))
    if not isinstance(raw, dict):
        return cfg
    for key in (
        "cycle_seconds",
        "ping_count",
        "ping_timeout_s",
        "tracepath_every_cycles",
        "max_ttl",
        "history_cycles",
        "trippy_report_cycles",
    ):
        if _finite(raw.get(key)):
            cfg[key] = raw[key]
    cfg["cycle_seconds"] = clamp(int(cfg["cycle_seconds"]), 15, 600)
    cfg["ping_count"] = clamp(int(cfg["ping_count"]), 1, 20)
    cfg["ping_timeout_s"] = clamp(int(cfg["ping_timeout_s"]), 1, 10)
    cfg["tracepath_every_cycles"] = clamp(int(cfg["tracepath_every_cycles"]), 1, 60)
    cfg["max_ttl"] = clamp(int(cfg["max_ttl"]), 5, 30)
    cfg["history_cycles"] = clamp(int(cfg["history_cycles"]), 10, 500)
    cfg["trippy_report_cycles"] = clamp(int(cfg["trippy_report_cycles"]), 3, 100)

    thr = raw.get("thresholds")
    if isinstance(thr, dict):
        for key in cfg["thresholds"]:
            if _finite(thr.get(key)):
                cfg["thresholds"][key] = float(thr[key])
    t = cfg["thresholds"]
    t["segment_warn_ms"] = clamp(t["segment_warn_ms"], 1, 1000)
    t["segment_crit_ms"] = clamp(t["segment_crit_ms"], t["segment_warn_ms"], 5000)
    t["loss_warn_pct"] = clamp(t["loss_warn_pct"], 0.1, 100)
    t["loss_crit_pct"] = clamp(t["loss_crit_pct"], t["loss_warn_pct"], 100)
    t["endpoint_warn_ms"] = clamp(t["endpoint_warn_ms"], 5, 5000)
    t["endpoint_crit_ms"] = clamp(t["endpoint_crit_ms"], t["endpoint_warn_ms"], 10000)

    targets = []
    seen = set()
    raw_targets = raw.get("targets")
    if isinstance(raw_targets, list):
        for i, item in enumerate(raw_targets[:MAX_TARGETS]):
            if not isinstance(item, dict) or not item.get("host"):
                continue
            # A host is passed to ping/tracepath/trip as an argument:
            # never let one read as an option or split.
            host = str(item["host"]).strip()
            if not host or host.startswith("-") or any(ch.isspace() for ch in host):
                continue
            tid = slugify(
                item.get("id") or item.get("name") or item.get("host"), "t%d" % i
            )
            base_tid = tid
            suffix = 2
            while tid in seen:
                tid = "%s-%d" % (base_tid, suffix)
                suffix += 1
            seen.add(tid)
            name = str(item.get("name") or item["host"])[:40]
            entry = {
                "id": tid,
                "name": name,
                "host": host[:255],
                "enabled": bool(item.get("enabled", True)),
            }
            # Service-port probing: the endpoint TCP connect check
            # (Tier 0.5) uses it now; per-hop TCP path is Tier 1.
            if item.get("protocol") == "tcp":
                port = item.get("port")
                if _finite(port) and 1 <= int(port) <= 65535:
                    entry["protocol"] = "tcp"
                    entry["port"] = int(port)
            # Per-target endpoint RTT thresholds override.
            override = item.get("thresholds")
            if isinstance(override, dict):
                cleaned = {}
                if _finite(override.get("warn_ms")):
                    cleaned["warn_ms"] = clamp(float(override["warn_ms"]), 10, 5000)
                if _finite(override.get("crit_ms")):
                    cleaned["crit_ms"] = clamp(float(override["crit_ms"]), 15, 10000)
                if "warn_ms" in cleaned and "crit_ms" in cleaned:
                    if cleaned["crit_ms"] < cleaned["warn_ms"] + 5:
                        cleaned["crit_ms"] = cleaned["warn_ms"] + 5
                    entry["thresholds"] = cleaned
            targets.append(entry)
            if _sources is not None:
                _sources.append(i)
    if isinstance(raw_targets, list):
        # An explicit list is the user's intent — even an empty one.
        # Deleting every path must not resurrect the defaults.
        cfg["targets"] = targets
    else:
        cfg["targets"] = json.loads(json.dumps(DEFAULT_CONFIG["targets"]))
    return cfg


def load_config(path):
    try:
        with open(path, encoding="utf-8") as fh:
            raw = json.load(fh)
    except FileNotFoundError:
        cfg = normalize_config(None)
        try:
            write_atomic(path, json.dumps(cfg, indent=1) + "\n")
        except OSError:
            pass
        return cfg, True
    except (OSError, ValueError, ArithmeticError):
        return normalize_config(None), False
    if not isinstance(raw, dict):
        # Valid JSON, invalid config: roots like null, [],
        # or "oops" parse cleanly but are not configurations.
        # normalize_config maps them to the defaults, so reporting
        # success here would swap the user's paths for the defaults
        # AND overwrite the last-valid cache in load_cfg. They take
        # the same broken-config path as unparseable files.
        return normalize_config(None), False
    return normalize_config(raw), True


# ---------------------------------------------------------------- probes

def run_cmd(argv, timeout):
    _rc, out, _err = run_cmd_full(argv, timeout)
    return out


def run_cmd_full(argv, timeout):
    """(returncode|None, stdout, stderr). None rc = the command could
    not run at all (missing binary, timeout, OS error). Probe
    failures must stay distinguishable instead of collapsing into a
    bare empty string."""
    try:
        proc = subprocess.run(
            argv, capture_output=True, text=True, timeout=timeout
        )
        return proc.returncode, proc.stdout or "", proc.stderr or ""
    except (OSError, subprocess.SubprocessError):
        return None, "", ""


def default_gateway():
    out = run_cmd(["ip", "route", "show", "default"], 5)
    match = re.search(r"^default via (\S+)", out, re.MULTILINE)
    return match.group(1) if match else None


PING_STATS = re.compile(
    r"(\d+) packets transmitted, (\d+) received.*?([\d.]+)% packet loss"
)
PING_RTT = re.compile(
    r"(?:rtt|round-trip)[^=]*=\s*([\d.]+)/([\d.]+)/([\d.]+)/([\d.]+)"
)


def probe_ping(host, count, timeout_s):
    """Return endpoint stats dict from one ping run. On failure the
    "error" field says WHY (probe-broken is not path-down): name
    resolution, probe failure, or unparseable output."""
    budget = count * timeout_s + 5
    rc, out, err = run_cmd_full(
        ["ping", "-n", "-c", str(count), "-W", str(timeout_s), "-q", host],
        budget,
    )
    stats = {
        "reachable": False,
        "rtt_avg_ms": None,
        "rtt_min_ms": None,
        "rtt_max_ms": None,
        "loss_pct": None,
        "jitter_ms": None,
        "error": None,
        "sent": None,
        "received": None,
    }
    match = PING_STATS.search(out)
    if not match:
        if rc is None:
            stats["error"] = "probe failed to run"
        elif (
            "unknown host" in err
            or "Name or service not known" in err
            or "Temporary failure in name resolution" in err
        ):
            stats["error"] = "name resolution failed"
        else:
            stats["error"] = "ping produced no stats"
        return stats
    sent, received, loss = int(match.group(1)), int(match.group(2)), float(match.group(3))
    stats["loss_pct"] = loss
    stats["sent"] = sent
    stats["received"] = received
    stats["reachable"] = received > 0
    rtt = PING_RTT.search(out)
    if rtt:
        stats["rtt_min_ms"] = float(rtt.group(1))
        stats["rtt_avg_ms"] = float(rtt.group(2))
        stats["rtt_max_ms"] = float(rtt.group(3))
        stats["jitter_ms"] = float(rtt.group(4))
    return stats


def reverse_name(ip):
    """PTR lookup via getent (NSS: /etc/hosts then DNS), 3s cap.
    Returns the canonical name or None. A name equal to the IP is
    treated as no name."""
    if not ip:
        return None
    out = run_cmd(["getent", "hosts", ip], 3)
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[1] != ip:
            return parts[1]
    return None


def resolve_names(ips):
    """Reverse-resolve a batch of IPs in parallel -> {ip: name|None}."""
    unique = [ip for ip in dict.fromkeys(ips) if ip]
    if not unique:
        return {}
    if len(unique) == 1:
        return {unique[0]: reverse_name(unique[0])}
    with ThreadPoolExecutor(max_workers=4) as pool:
        names = list(pool.map(reverse_name, unique))
    return dict(zip(unique, names))


def probe_tcp(host, port, timeout_s, attempts=3):
    """Endpoint TCP connect check (Tier 0.5): is the service port
    answering, and how fast does the handshake complete? Returns
    {port, status, connect_ms, ok_count, attempts} where status is
    open | refused | timeout | unreachable | unresolved. Each attempt
    walks the resolved addresses in order until one connects (the
    socket.create_connection strategy); connect_ms is the best
    (minimum) successful handshake time."""
    try:
        # getaddrinfo has no timeout parameter; bound it so a wedged
        # resolver cannot stall the whole cycle (the bound is
        # real — a `with` pool would wait on shutdown).
        infos = _getaddrinfo_bounded(
            host, port, 5.0, proto=socket.IPPROTO_TCP
        )
    except Exception:
        return {"port": port, "status": "unresolved", "connect_ms": None,
                "ok_count": 0, "attempts": attempts}
    addrs = []
    for info in infos:
        if info[4] not in addrs:
            addrs.append(info[4])
    if not addrs:
        return {"port": port, "status": "unresolved", "connect_ms": None,
                "ok_count": 0, "attempts": attempts}
    deadline = time.monotonic() + timeout_s * attempts
    best = None
    ok_count = 0
    fail_rank = {"timeout": 1, "unreachable": 2, "refused": 3}
    worst_fail = None
    for _ in range(attempts):
        round_fail = None
        for sockaddr in addrs:
            if time.monotonic() > deadline:
                break
            sock = socket.socket(
                socket.AF_INET6 if len(sockaddr) == 4 else socket.AF_INET,
                socket.SOCK_STREAM,
            )
            try:
                sock.settimeout(timeout_s)
                started = time.perf_counter()
                err = sock.connect_ex(sockaddr)
                elapsed = (time.perf_counter() - started) * 1000.0
            except OSError:
                err = errno.EIO
            finally:
                sock.close()
            if err == 0:
                ok_count += 1
                best = elapsed if best is None else min(best, elapsed)
                round_fail = None
                break
            if err == errno.ECONNREFUSED:
                cls = "refused"
            elif err in (errno.EHOSTUNREACH, errno.ENETUNREACH):
                cls = "unreachable"
            else:
                cls = "timeout"
            if round_fail is None or fail_rank[cls] > fail_rank[round_fail]:
                round_fail = cls
        if round_fail is not None and (
            worst_fail is None or fail_rank[round_fail] > fail_rank[worst_fail]
        ):
            worst_fail = round_fail
        if time.monotonic() > deadline:
            break
    if ok_count:
        status = "open"
    else:
        status = worst_fail or "timeout"
    return {
        "port": port,
        "status": status,
        "connect_ms": round(best, 3) if best is not None else None,
        "ok_count": ok_count,
        "attempts": attempts,
    }


TRACE_HOP = re.compile(r"^\s*(\d+):\s+(\S+)(?:\s+.*?([\d.]+)ms)?", re.MULTILINE)


def parse_tracepath(out):
    """Parse `tracepath -n` output into [{ttl, host, rtt_ms|None}].

    tracepath may print a TTL twice (duplicate replies) — first wins.
    When the destination never answers the UDP probe, tracepath keeps
    going to max TTL through silent hops; keep at most 3 silent hops
    past the last responder and drop the tail.
    """
    by_ttl = {}
    for line in out.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("Resume:"):
            continue
        match = re.match(r"^(\d+)[?:]?\s+(.*)$", stripped)
        if not match:
            continue
        ttl = int(match.group(1))
        rest = match.group(2)
        if ttl == 0 or "pmtu" in rest:
            continue
        if "no reply" in rest or rest.startswith("!"):
            entry = {"ttl": ttl, "host": None, "rtt_ms": None}
        else:
            host_match = re.match(r"(\S+)", rest)
            host = host_match.group(1) if host_match else None
            try:
                ipaddress.ip_address(host)
            except ValueError:
                # tracepath -n prints responders as numeric addresses;
                # anything else is an error line ("send: Network is
                # unreachable" while offline), never a hop.
                continue
            rtt_match = re.search(r"([\d.]+)ms", rest)
            entry = {
                "ttl": ttl,
                "host": host,
                "rtt_ms": float(rtt_match.group(1)) if rtt_match else None,
            }
        existing = by_ttl.get(ttl)
        if existing is not None and not (
            existing["host"] is None and entry["host"] is not None
        ):
            # First responder wins — but a "no reply" placeholder must
            # yield to a real response for the same TTL.
            continue
        by_ttl[ttl] = entry
    hops = [by_ttl[ttl] for ttl in sorted(by_ttl)]
    last_live = max(
        (i for i, h in enumerate(hops) if h["host"] is not None), default=-1
    )
    if last_live >= 0:
        hops = hops[: last_live + 4]  # last responder + up to 3 silent hops
    return hops


TRACEPATH_DEADLINE_S = 45


def _is_ip(text):
    try:
        ipaddress.ip_address(text)
        return True
    except ValueError:
        return False


def probe_tracepath(host, max_ttl):
    """Stream tracepath output and stop early: once 4 consecutive hops
    past the last responder stay silent, the destination has almost
    certainly been passed (it just doesn't answer UDP probes) — kill
    the trace instead of burning ~3s per remaining TTL. Hard cap 45s.
    Returns (hops, reached): reached is evidence the trace actually
    arrived (tracepath's own "reached" line, or the last responding
    hop IS the target) — the early stop alone cannot prove it.
    The deadline is a wall clock enforced by the consumer loop:
   stdout is drained on a reader thread into a queue, so a
    child that emits nothing at all — stuck in its own name
    resolution, say — is still killed at the deadline instead of
    blocking the whole snapshot cycle on a silent pipe."""
    try:
        proc = subprocess.Popen(
            ["stdbuf", "-oL", "tracepath", "-n", "-m", str(max_ttl), host],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        )
    except OSError:
        return [], False
    lines = []
    seen_live = False
    silent_run = 0
    saw_reached = False
    deadline = time.monotonic() + TRACEPATH_DEADLINE_S
    line_queue = queue.Queue()

    def _reader():
        try:
            for line in proc.stdout:
                line_queue.put(line)
        except (OSError, ValueError):
            pass
        finally:
            # The reader owns the pipe: close it at EOF rather than
            # leaving the descriptor to garbage collection.
            try:
                proc.stdout.close()
            except (OSError, ValueError):
                pass
            line_queue.put(None)

    threading.Thread(target=_reader, daemon=True).start()
    try:
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            try:
                line = line_queue.get(timeout=remaining)
            except queue.Empty:
                break
            if line is None:
                break
            lines.append(line)
            stripped = line.strip()
            if "reached" in stripped:
                saw_reached = True
                break
            match = re.match(r"^(\d+)[?:]?\s+(.*)$", stripped)
            if match and "pmtu" not in match.group(2) and (
                "no reply" in match.group(2)
                or _is_ip(match.group(2).split()[0])
            ):
                if "no reply" in match.group(2):
                    if seen_live:
                        silent_run += 1
                        if silent_run >= 4:
                            break
                else:
                    seen_live = True
                    silent_run = 0
    except OSError:
        pass
    finally:
        try:
            proc.kill()
        except OSError:
            pass
        try:
            proc.wait(timeout=5)
        except (OSError, subprocess.SubprocessError):
            pass
    hops = parse_tracepath("".join(lines))
    reached = saw_reached
    if not reached:
        live = [h["host"] for h in hops if h["host"] is not None]
        reached = bool(live) and live[-1] == host
    return hops, reached


# ------------------------------------------------------- Tier 1 (Trippy)

# The Tier 1 parser is pinned to captured Trippy 0.13 `--mode json`
# output. Other versions stay on Tier 0 until their output is
# captured and validated — never parse against assumed key names.
TRIPPY_SUPPORTED = (0, 13)

_DECIMAL_RE = re.compile(r"^-?\d+(\.\d+)?$")


def _decimal(value):
    """Trippy 0.13 serializes its fixed-point decimals as STRINGS
    ("0.00", "20.62") in JSON reports — accept a real number or a
    strict decimal string; anything else is not a measurement."""
    if isinstance(value, bool):
        return None
    if isinstance(value, (int, float)):
        return float(value) if math.isfinite(value) else None
    if isinstance(value, str) and _DECIMAL_RE.match(value.strip()):
        return float(value)
    return None


def parse_trippy_report(text):
    """Parse and validate one Trippy JSON report. Returns
    {"target_ip": str|None, "hops": [{ttl, hosts, host, sent, recv,
    loss_pct, rtt_last_ms, rtt_avg_ms, rtt_best_ms, rtt_worst_ms,
    jitter_ms}]}. Raises ValueError on any structural problem — a
    report is accepted whole or not at all, so partial Tier 1
    evidence can never contaminate Tier 0 fallback.

    Strict about the fields Pathwatch consumes, tolerant of extra
    keys (0.13 also emits tos/nat/extensions/javg/...). A hop with
    recv == 0 carries NO RTT measurement: 0.13 prints 0.00 for its
    RTT fields, which must become None here, never a 0 ms reading.
    Duplicate TTLs: the first entry wins unless it heard nothing and
    the later one did."""
    try:
        root = json.loads(text)
    except ValueError as exc:
        raise ValueError("report is not JSON: %s" % exc)
    if not isinstance(root, dict):
        raise ValueError("report root is not an object")
    raw_hops = root.get("hops")
    if not isinstance(raw_hops, list) or not raw_hops:
        raise ValueError("report has no hops list")
    target_ip = None
    info = root.get("info")
    if isinstance(info, dict) and isinstance(info.get("target"), dict):
        ip = info["target"].get("ip")
        if isinstance(ip, str) and ip:
            target_ip = ip
    by_ttl = {}
    for raw in raw_hops:
        if not isinstance(raw, dict):
            raise ValueError("hop is not an object")
        ttl = raw.get("ttl")
        if not isinstance(ttl, int) or isinstance(ttl, bool) or not 1 <= ttl <= 255:
            raise ValueError("hop has invalid ttl %r" % (ttl,))
        raw_hosts = raw.get("hosts")
        if not isinstance(raw_hosts, list):
            raise ValueError("hop %d hosts is not a list" % ttl)
        hosts = []
        for entry in raw_hosts:
            if not isinstance(entry, dict) or not isinstance(entry.get("ip"), str):
                raise ValueError("hop %d has a malformed host entry" % ttl)
            if entry["ip"] not in hosts:
                hosts.append(entry["ip"])
        sent = raw.get("sent")
        recv = raw.get("recv")
        if not _finite(sent) or not _finite(recv):
            raise ValueError("hop %d has invalid sent/recv" % ttl)
        sent = int(sent)
        recv = int(recv)
        if sent < 0 or recv < 0 or recv > sent:
            raise ValueError("hop %d has impossible counters" % ttl)
        loss = _decimal(raw.get("loss_pct"))
        if loss is None or not 0.0 <= loss <= 100.0:
            raise ValueError("hop %d has invalid loss_pct" % ttl)

        def _rtt(key):
            value = _decimal(raw.get(key))
            if recv == 0 or value is None:
                return None
            return round(value, 3)

        hop = {
            "ttl": ttl,
            "hosts": hosts,
            # Deterministic ECMP representative: the numerically-first
            # observed address, so run-to-run ordering changes in the
            # report cannot flap route-change detection.
            "host": sorted(hosts)[0] if hosts else None,
            "sent": sent,
            "recv": recv,
            "loss_pct": round(loss, 2),
            "rtt_last_ms": _rtt("last"),
            "rtt_avg_ms": _rtt("avg"),
            "rtt_best_ms": _rtt("best"),
            "rtt_worst_ms": _rtt("worst"),
            "jitter_ms": _rtt("jitter"),
        }
        existing = by_ttl.get(ttl)
        if existing is not None and not (
            existing["recv"] == 0 and hop["recv"] > 0
        ):
            continue
        by_ttl[ttl] = hop
    hops = [by_ttl[ttl] for ttl in sorted(by_ttl)]
    return {"target_ip": target_ip, "hops": hops}


def trippy_route(parsed):
    """Route policy over a parsed report (kept out of the pure
    parser): build daemon route hops + per-ttl observations, decide
    `reached`, and trim the silent tail the way parse_tracepath does
    (last responder + at most 3 silent hops)."""
    hops = parsed["hops"]
    target_ip = parsed["target_ip"]
    route = [
        {
            "ttl": h["ttl"],
            "host": h["host"],
            "hosts": h["hosts"],
            "rtt_ms": h["rtt_avg_ms"],
        }
        for h in hops
    ]
    reached = bool(target_ip) and any(
        target_ip in h["hosts"] for h in hops
    )
    last_live = max(
        (i for i, h in enumerate(route) if h["host"] is not None), default=-1
    )
    if last_live >= 0:
        route = route[: last_live + 4]
    keep = {h["ttl"] for h in route}
    obs = {h["ttl"]: h for h in hops if h["ttl"] in keep}
    return route, obs, reached


def probe_trippy(trip_path, host, report_cycles, max_ttl, protocol, port,
                 timeout_s):
    """Run one bounded Trippy report batch. Returns (parsed, None)
    or (None, (reason_code, detail)). The batch gets a hard wall
    clock deadline via subprocess.run's timeout (which kills and
    reaps the child) — never the line-driven pattern probe_tracepath
    uses, whose own docstring admits a silent process evades it."""
    argv = [
        trip_path,
        "--mode", "json",
        "--report-cycles", str(report_cycles),
        "--max-ttl", str(max_ttl),
    ]
    if protocol == "tcp":
        # Trippy 0.13: the port flag is --target-port (default 80);
        # there is no --port.
        argv += ["--protocol", "tcp", "--target-port", str(port)]
    argv.append(host)
    try:
        proc = subprocess.run(
            argv, capture_output=True, text=True, timeout=timeout_s
        )
    except subprocess.TimeoutExpired:
        return None, ("timeout", "report exceeded %ss" % timeout_s)
    except OSError as exc:
        return None, ("spawn_error", str(exc)[:120])
    stderr = (proc.stderr or "").strip()
    if proc.returncode != 0:
        first = stderr.splitlines()[0][:160] if stderr else ""
        # Captured on the real binary: a caps-less trip
        # exits 1 with "Error: privileges are required".
        if "privileges are required" in stderr:
            return None, ("privilege_error", first or "privileges are required")
        return None, (
            "exit_%d" % proc.returncode,
            first or "exit %d" % proc.returncode,
        )
    if not (proc.stdout or "").strip():
        return None, ("empty_output", "trip produced no output")
    try:
        parsed = parse_trippy_report(proc.stdout)
    except ValueError as exc:
        return None, ("invalid_json", str(exc)[:160])
    return parsed, None


# ---------------------------------------------------------------- health

def engine_error_summary(reason, detail):
    """Trippy failure -> a few plain words for the panel. The
    raw diagnostic stays in the event log; this is the headline."""
    text = str(detail or "").strip()
    low = text.lower()
    if "dns lookup failed" in low or "failed to resolve" in low:
        return "DNS lookup failed"
    if "network is unreachable" in low or "connect error" in low:
        return "network unreachable"
    if reason == "privilege_error" or "permission" in low:
        return "no raw-probe permission"
    if reason == "timeout":
        return "report timed out"
    if reason in ("invalid_json", "empty_output", "empty_report"):
        return "unreadable report"
    if reason == "silent_report":
        return "no replies heard"
    if reason == "spawn_error":
        return "could not start"
    first = text.splitlines()[0] if text else ""
    first = re.sub(r"^((error|io error):\s*)+", "", first, flags=re.I)
    return first[:80] or None


def classify(value, warn, crit):
    if value is None:
        return "unknown"
    if value >= crit:
        return "crit"
    if value >= warn:
        return "warn"
    return "ok"


def worst_state(*states):
    # Combination order, NOT the damping order: "unknown" must outrank
    # "ok" (no evidence is not a clean bill of health) but never a
    # measured warn/crit/down. STATE_RANK stays as-is for the dampers.
    order = {"ok": 0, "unknown": 1, "warn": 2, "crit": 3, "down": 4}
    best = "ok"
    for state in states:
        if order.get(state, 1) > order.get(best, 0):
            best = state
    return best


def aggregate_bar_state(states):
    """Bar health = the worst target state, order-independent, so an
    unmeasured path in the list can never be hidden by a later ok
    and the bar never claims "all paths healthy" over it."""
    if not states:
        return "unknown"
    return worst_state(*states)


class _Damp:
    """One flap-damping channel: a worse state needs 2 consecutive
    confirmations before it publishes; recovery publishes at once.

    Confirmation runs on TWO rules. The exact rule (kept)
    confirms the same raw state twice — it is also the only path
    out of unknown toward ok, which has no severity floor. The
    floor rule counts consecutive observations at-or-above each
    severity floor: two at a floor publish that floor, so
    alternating warn/crit can't reset the counter every cycle and
    leave ok published over degraded measurements."""

    _FLOOR_STATE = {1: "warn", 2: "crit", 3: "down"}

    def __init__(self):
        self.state = "unknown"
        self.pending = None
        self.count = 0
        self._runs = {1: 0, 2: 0, 3: 0}

    def update(self, raw):
        if STATE_RANK.get(raw, -1) <= STATE_RANK.get(self.state, -1):
            self.pending = None
            self.count = 0
            self._runs = {1: 0, 2: 0, 3: 0}
            self.state = raw
            return self.state
        if self.pending == raw:
            self.count += 1
        else:
            self.pending = raw
            self.count = 1
        rank = STATE_RANK.get(raw, -1)
        for level in (1, 2, 3):
            self._runs[level] = (
                self._runs[level] + 1 if rank >= level else 0
            )
        if self.count >= 2:
            self.state = raw
            self.pending = None
            self.count = 0
            self._runs = {1: 0, 2: 0, 3: 0}
            return self.state
        for level in (3, 2, 1):
            if self._runs[level] >= 2:
                self.state = self._FLOOR_STATE[level]
                break
        return self.state


# Past this many distinct resolved addresses, a hostname
# is a demonstrated rotating pool and new members don't count
# as repoints for destination-evidence purposes.
_SEEN_IP_LIMIT = 16


def _net_key(ip):
    """Coarse network identity of an address for pool detection:
    the /16 for IPv4, the /48 for IPv6. Anycast and CDN pools are
    allocated in adjacent ranges, so a name answering from a range
    it has used before is rotating, not repointing.

    Computed with ipaddress — splitting compressed IPv6
    text on ":" does not yield the first three expanded hextets
    (2001:db8::1 and 2001:db8:0:1::1 keyed differently despite
    sharing a /48)."""
    try:
        addr = ipaddress.ip_address(ip)
    except ValueError:
        return ip
    prefix = 48 if addr.version == 6 else 16
    net = ipaddress.ip_network("%s/%d" % (ip, prefix), strict=False)
    return str(net.network_address)


_LOCAL_NETS = tuple(
    ipaddress.ip_network(n)
    for n in (
        "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16",
        "100.64.0.0/10", "169.254.0.0/16", "127.0.0.0/8",
        "::1/128", "fe80::/10", "fc00::/7",
    )
)


def _is_local(ip):
    """Private / link-local / shared (CGNAT) space. Pool behavior
    — many machines answering under one name from adjacent ranges
    — is a public-internet CDN phenomenon; on local address space
    a new address is a different machine (moving a host from
    192.168.1.10 to 192.168.1.20 must not inherit the old host's loss
    window and damping)."""
    try:
        addr = ipaddress.ip_address(ip)
    except ValueError:
        return False
    if addr.is_loopback or addr.is_link_local or addr.is_multicast \
            or addr.is_unspecified or addr.is_reserved:
        return True
    return any(addr in net for net in _LOCAL_NETS)


def _classify_move(tracker, new_ip):
    """Pool classification for a destination change.

    Returns (pool, why) and maintains tracker.seen_ips. A change
    is a POOL move when the new address is one the name has used
    before; or — for public addresses only — when it sits in a
    network range the name has used before, or the name has
    already shown a large pool (> _SEEN_IP_LIMIT distinct
    addresses). Anything else is a repoint: a genuinely different
    destination whose predecessor's evidence must not carry over.
    """
    if new_ip in tracker.seen_ips:
        return True, "known address"
    pool, why = False, ""
    if not _is_local(new_ip):
        key = _net_key(new_ip)
        if any(_net_key(s) == key for s in tracker.seen_ips):
            pool, why = True, "known address range"
        elif len(tracker.seen_ips) >= _SEEN_IP_LIMIT:
            pool, why = True, "demonstrated pool"
    tracker.seen_ips.append(new_ip)
    tracker.seen_ips = tracker.seen_ips[-32:]
    return pool, why


class TargetTracker:
    """Per-target memory across cycles: route cache, silent streaks,
    flap damping, state_since, history ring.

    Damping runs in TWO channels — endpoint (fresh ping/TCP
    evidence every cycle) and hop (route evidence, only updated on
    cycles where a discovery actually ran), so a cached trace sample
    can never confirm ITSELF and escalate a path with no new
    measurement."""

    def __init__(self, history_cycles):
        self.route = []               # last discovered [{ttl, host, rtt_ms}]
        self.route_hosts = []         # host sequence for change detection
        self.route_at = None
        self.last_cycle_at = None     # wall time of last processed cycle
        self.route_age = 0            # cycles since last discovery
        self.route_reached = False    # last discovery reached the target
        self.route_stale = False      # last discovery attempt failed
        self.silent_streak = {}       # ttl -> consecutive silent rounds
        self.damp_ep = _Damp()
        self.damp_hop = _Damp()
        self.state = "unknown"        # combined published state
        self.state_since = now_iso()
        self.history = []             # [{t, state, rtt_avg_ms, loss_pct}]
        self.history_cycles = history_cycles
        self.names = {}               # ip -> reverse-DNS name | None (cached)
        self.host_key = None          # effective host this tracker serves
        self.endpoint_ip = None       # resolved numeric IP of the target
        # Resolution bookkeeping for destination-change
        # handling — the last resolve_ip answer, and the bounded
        # history of addresses this name has resolved to (pool
        # membership: a returning address is the same destination,
        # a never-seen one is a repoint until proven pool).
        self.resolved_ip = None
        self.seen_ips = []
        self.loss_samples = deque(maxlen=10)  # (sent, received) per cycle
        # Tier 1: engine that produced the current route, per-ttl
        # Trippy host sets for ECMP-aware change detection, the last
        # successful batch's observations, and fallback bookkeeping.
        self.engine = "tier0"
        self.route_sets = []          # per-hop frozenset of observed hosts
        self.t1_obs = {}              # ttl -> parsed Trippy hop (last batch)
        self.t1_fresh = False         # a Tier 1 batch succeeded THIS cycle
        self.cycle_engine = "tier0"   # engine credited for this cycle
        self.fallback_until = 0       # daemon cycle to retry Tier 1 at
        self.fallback_reason = None
        self.fallback_since = None
        self.fallback_detail = None   # short human cause

    def loss_window(self):
        """Aggregate endpoint loss over the recent sample window.
        Returns (loss_pct, total_sent) once at least 3 cycles of
        samples exist, else (None, 0). Per-cycle loss with 10 pings
        moves in 10-point steps — the 5% warn threshold can never
        fire — so health is judged on this window."""
        if len(self.loss_samples) < 3:
            return None, 0
        sent = sum(s for s, _r in self.loss_samples)
        received = sum(r for _s, r in self.loss_samples)
        if sent <= 0:
            return None, 0
        return round(100.0 * (1.0 - received / sent), 1), sent

    def ensure_names(self, ips):
        """Resolve and cache reverse names for any IPs not yet looked
        up (including negative results, so a nameless hop is only ever
        queried once per daemon run)."""
        missing = [ip for ip in dict.fromkeys(ips) if ip and ip not in self.names]
        if missing:
            self.names.update(resolve_names(missing))

    def note_discovery(self, hops, when, reached):
        hosts = [h["host"] for h in hops]
        # Tier 1 hops carry every observed ECMP address; Tier 0 hops
        # carry at most one. Sets make change detection immune to
        # ECMP ordering shuffles.
        sets = [
            frozenset(h.get("hosts") or ([h["host"]] if h["host"] else []))
            for h in hops
        ]
        changed = bool(self.route_hosts) and (
            hosts != self.route_hosts or sets != self.route_sets
        )
        added, removed = [], []
        if changed:
            old = set().union(*self.route_sets) if self.route_sets else {
                h for h in self.route_hosts if h is not None
            }
            new = set().union(*sets) if sets else set()
            added = sorted(new - old)
            removed = sorted(old - new)
        self.route = hops
        self.route_hosts = hosts
        self.route_sets = sets
        self.route_at = when
        self.route_age = 0
        self.route_reached = bool(reached)
        self.route_stale = False
        for hop in hops:
            if hop["host"] is None:
                self.silent_streak[hop["ttl"]] = (
                    self.silent_streak.get(hop["ttl"], 0) + 1
                )
            else:
                self.silent_streak[hop["ttl"]] = 0
        return changed, added, removed

    def push_history(self, entry):
        self.history.append(entry)
        overflow = len(self.history) - self.history_cycles
        if overflow > 0:
            del self.history[:overflow]


def build_target_snapshot(tcfg, tracker, endpoint, cfg, route_changed, tcp=None,
                          fresh_route=False, gw_missing=False):
    thr = cfg["thresholds"]
    hops_out = []
    prev_rtt = None
    worst_hop = None
    hop_worst = "ok"
    later_responds = [h["host"] is not None for h in tracker.route]
    # Tier 1 measurements: only a batch that succeeded THIS
    # cycle publishes per-hop loss/distribution values — a retained
    # route from an earlier batch is topology, not current evidence.
    t1 = tracker.t1_obs if tracker.t1_fresh else {}
    dest_loss = None
    if t1:
        for ttl in sorted(t1):
            if tracker.endpoint_ip and tracker.endpoint_ip in t1[ttl]["hosts"]:
                dest_loss = t1[ttl]["loss_pct"]

    for idx, hop in enumerate(tracker.route):
        responded = hop["host"] is not None
        segment = None
        if responded and hop["rtt_ms"] is not None:
            segment = hop["rtt_ms"] if prev_rtt is None else max(
                0.0, hop["rtt_ms"] - prev_rtt
            )
            segment = round(segment, 3)
            prev_rtt = hop["rtt_ms"]
        state = classify(segment, thr["segment_warn_ms"], thr["segment_crit_ms"])
        if not responded:
            silent_long = tracker.silent_streak.get(hop["ttl"], 0) >= 3 and any(
                later_responds[idx + 1 :]
            )
            state = "silent" if silent_long else "unknown"
        elif state in ("warn", "crit"):
            hop_worst = worst_state(hop_worst, state)
            # A stale route's measurements are display-only: they
            # expire from the aggregate (hop_raw below) AND from
            # incident attribution, so a cached crit segment can't
            # outrank a live warn endpoint for worst_hop.
            if not tracker.route_stale and (
                worst_hop is None or STATE_RANK[state] > STATE_RANK[worst_hop["state"]]
            ):
                worst_hop = {
                    "ttl": hop["ttl"],
                    "host": hop["host"],
                    "state": state,
                    "kind": "segment",
                    # Whole milliseconds, like every other summary
                    # figure; segment_ms keeps the precision.
                    "reason": "segment %.0f ms" % segment,
                }
        entry = {
            "ttl": hop["ttl"],
            "host": hop["host"],
            "name": tracker.names.get(hop["host"]) if responded else None,
            "responded": responded,
            "rtt_avg_ms": hop["rtt_ms"],
            "rtt_best_ms": None,  # Tier 1 (Trippy) fills these below
            "rtt_worst_ms": None,
            "segment_ms": segment,
            "loss_pct": None,  # Tier 0: no true per-hop loss
            # Not measured on Tier 0 — null, not an invented 0.0.
            "forward_loss_pct": None,
            "state": state,
        }
        # Cached ECMP membership is topology, not measurement:
        # a retained Tier 1 route publishes its hops' address
        # sets even on cycles with no fresh Tier 1 observation,
        # so the panel's destination matching keeps its
        # evidence. A fresh observation below overwrites
        # with the current report's set. Tier 0 routes carry no
        # address set and none is invented.
        if hop.get("hosts"):
            entry["hosts"] = hop["hosts"]
        obs = t1.get(hop["ttl"])
        if obs is not None:
            entry["hosts"] = obs["hosts"]
            entry["sent"] = obs["sent"]
            entry["received"] = obs["recv"]
            entry["rtt_last_ms"] = obs["rtt_last_ms"]
            entry["rtt_best_ms"] = obs["rtt_best_ms"]
            entry["rtt_worst_ms"] = obs["rtt_worst_ms"]
            entry["jitter_ms"] = obs["jitter_ms"]
            entry["loss_pct"] = obs["loss_pct"]
            entry["loss_status"] = None
            # Forward-loss confirmation: a hop's measured
            # loss is CONFIRMED only when the destination itself lost
            # nearly as much in the same report (within 5 points) —
            # proof the loss propagates end to end rather than one
            # router deprioritizing probes (the classic ICMP
            # rate-limit mirage, seen live on this network: a mid hop
            # at 10–30% loss with a 0% destination). Unconfirmed loss
            # is displayed but never moves health. When the
            # destination never appears in the report, confirmation
            # is unknown. Only the forward (destination) share of the
            # loss is ever charged to the path.
            if obs["loss_pct"] > 0:
                if dest_loss is None:
                    entry["loss_status"] = "unknown"
                elif abs(obs["loss_pct"] - dest_loss) <= 5.0:
                    entry["loss_status"] = "confirmed"
                    entry["forward_loss_pct"] = dest_loss
                    if responded:
                        fstate = classify(
                            dest_loss, thr["loss_warn_pct"], thr["loss_crit_pct"]
                        )
                        if fstate in ("warn", "crit"):
                            hop_worst = worst_state(hop_worst, fstate)
                            entry["state"] = worst_state(state, fstate)
                            if not tracker.route_stale and (
                                worst_hop is None
                                or STATE_RANK[fstate]
                                > STATE_RANK[worst_hop["state"]]
                            ):
                                worst_hop = {
                                    "ttl": hop["ttl"],
                                    "host": hop["host"],
                                    "state": fstate,
                                    "kind": "forward_loss",
                                    "reason": "forward loss %.0f%%" % dest_loss,
                                }
                else:
                    entry["loss_status"] = "unconfirmed"
        hops_out.append(entry)

    ep_warn = thr["endpoint_warn_ms"]
    ep_crit = thr["endpoint_crit_ms"]
    override = tcfg.get("thresholds")
    if override:
        ep_warn = override.get("warn_ms", ep_warn)
        ep_crit = override.get("crit_ms", ep_crit)
    tcp_open = bool(tcp) and tcp["status"] == "open"
    tcp_state = None
    if tcp:
        if tcp_open:
            # The port answering is evidence, not a free pass: judge
            # the handshake by the endpoint latency thresholds, and
            # count dropped attempts as degradation (a 1200 ms
            # 1-of-3 open is not "ok").
            tcp_state = classify(tcp["connect_ms"], ep_warn, ep_crit)
            if tcp["ok_count"] < tcp["attempts"]:
                tcp_state = worst_state(tcp_state, "warn")
        elif tcp["status"] == "unresolved":
            # The probe itself failed (name resolution): no connection
            # was ever attempted, so this is no evidence about the
            # service — never a measured crit. But it is not
            # "no channel" either: a configured check that could not
            # run caps the verdict at unknown rather than letting the
            # path publish healthy on the other channels alone.
            # Refused, timeout, and unreachable below ARE
            # measured outcomes.
            tcp_state = "unknown"
        else:
            tcp_state = "crit"
    loss_for_health = endpoint["loss_pct"]
    window_loss, window_sent = tracker.loss_window()
    if window_loss is not None:
        loss_for_health = window_loss
    if gw_missing:
        endpoint_state = "down"
    elif endpoint.get("error"):
        # The ping probe itself failed (DNS, missing ping): the ping
        # channel contributes "unknown", never "the path is down"
        # — but a probe failure must not suppress INDEPENDENT
        # TCP evidence: an open port still witnesses
        # reachability, and a measured refusal/timeout still
        # publishes crit. Only when TCP has no measured outcome
        # either (unresolved, or not configured) is the endpoint
        # honestly unknown.
        if tcp_open:
            endpoint_state = tcp_state
        elif tcp_state == "crit":
            endpoint_state = tcp_state
        else:
            endpoint_state = "unknown"
    elif not endpoint["reachable"] and not tcp_open:
        endpoint_state = "down"
    else:
        endpoint_state = worst_state(
            classify(endpoint["rtt_avg_ms"], ep_warn, ep_crit),
            classify(loss_for_health, thr["loss_warn_pct"], thr["loss_crit_pct"]),
        )
        if tcp_open and not endpoint["reachable"]:
            # ICMP is filtered but the service answers: the port is
            # the reachability witness, not the ping.
            endpoint_state = tcp_state
        elif tcp_state:
            endpoint_state = worst_state(endpoint_state, tcp_state)
    # A stale route is displayed but is not current evidence.
    hop_raw = "unknown" if tracker.route_stale else hop_worst
    ep_state = tracker.damp_ep.update(endpoint_state)
    if fresh_route or hop_raw == "ok":
        # A cached all-clear may re-confirm itself: it asserts that
        # nothing is wrong, and self-confirmation only matters for
        # ESCALATION — one bad sample must never talk itself into
        # warn/crit. warn/crit/down from the cache are never fed.
        # Without this, the hop channel needs a second discovery
        # (up to tracepath_every_cycles away) just to leave
        # "unknown" after every daemon start.
        hop_state = tracker.damp_hop.update(hop_raw)
    elif tracker.route_stale:
        # Discovery failed: the cached route is display-only and its
        # warn/crit must still never be fed (above). Freezing the
        # damper would freeze the last verdict too, so feed the
        # honest current evidence ("unknown") and let stale state
        # expire through the damper's own de-escalation.
        hop_state = tracker.damp_hop.update(hop_raw)
    else:
        hop_state = tracker.damp_hop.state
    raw_state = worst_state(endpoint_state, hop_raw)
    state = worst_state(ep_state, hop_state)
    if state != tracker.state:
        tracker.state = state
        tracker.state_since = now_iso()
    ep_ip = tcfg["host"]
    if ep_ip == "auto" and tracker.route:
        ep_ip = tracker.route[0]["host"]

    if endpoint_state in ("warn", "crit", "down", "unknown") and (
        worst_hop is None
        or STATE_RANK.get(endpoint_state, -1)
        >= STATE_RANK.get(worst_hop["state"], -1)
    ):
        # The metric that determined the incident rides along so the
        # panel can show the applicable thresholds — an endpoint
        # LOSS incident judged by the RTT ruler is a false context.
        metric = "none"
        tcp_basis = None
        if gw_missing:
            reason = "no default gateway"
        elif (
            tcp
            and not tcp_open
            and tcp_state == endpoint_state
            and endpoint_state in ("warn", "crit")
        ):
            # A measured TCP outcome outranks a ping probe error as
            # the diagnosis: the error explains the ping channel
            # only, not the incident.
            metric = "tcp"
            tcp_basis = "availability"
            reason = "tcp/%d %s" % (
                tcp["port"],
                {
                    "refused": "refused",
                    "timeout": "no reply",
                    "unreachable": "unreachable",
                    "unresolved": "unresolved",
                }.get(tcp["status"], tcp["status"]),
            )
        elif endpoint.get("error") and not tcp_open:
            reason = endpoint["error"]
        elif not endpoint["reachable"] and not tcp_open:
            reason = "unreachable"
        elif tcp and not tcp_open and tcp_state == endpoint_state:
            metric = "tcp"
            tcp_basis = "availability"
            reason = "tcp/%d %s" % (
                tcp["port"],
                {
                    "refused": "refused",
                    "timeout": "no reply",
                    "unreachable": "unreachable",
                    "unresolved": "unresolved",
                }.get(tcp["status"], tcp["status"]),
            )
        elif (
            tcp
            and tcp_open
            and tcp_state == endpoint_state
            and endpoint_state in ("warn", "crit")
        ):
            metric = "tcp"
            # Which TCP criterion determined the severity rides
            # along as a structured field: the panel must
            # not have to guess it from the reason text, which
            # can name the partial replies while latency caused
            # the crit.
            lat_state = classify(tcp["connect_ms"], ep_warn, ep_crit)
            partial = tcp["ok_count"] < tcp["attempts"]
            if partial and lat_state != "ok":
                # Latency reached the published severity too
                # (the partial floor alone caps at warn): name
                # both, latency first.
                tcp_basis = "latency+replies"
                reason = "tcp/%d slow %.0f ms · %d/%d replies" % (
                    tcp["port"],
                    tcp["connect_ms"] or 0,
                    tcp["ok_count"],
                    tcp["attempts"],
                )
            elif partial:
                tcp_basis = "replies"
                reason = "tcp/%d open · %d/%d replies" % (
                    tcp["port"],
                    tcp["ok_count"],
                    tcp["attempts"],
                )
            else:
                tcp_basis = "latency"
                reason = "tcp/%d slow %.0f ms" % (
                    tcp["port"],
                    tcp["connect_ms"] or 0,
                )
        elif (
            loss_for_health
            and classify(
                loss_for_health, thr["loss_warn_pct"], thr["loss_crit_pct"]
            ) != "ok"
            and STATE_RANK.get(
                classify(
                    loss_for_health, thr["loss_warn_pct"], thr["loss_crit_pct"]
                ),
                -1,
            )
            >= STATE_RANK.get(
                classify(endpoint["rtt_avg_ms"], ep_warn, ep_crit), -1
            )
        ):
            # Blame loss only when loss actually produced the
            # endpoint severity, so incidental nonzero loss never
            # masks a latency diagnosis (300 ms + 0.1% loss is a
            # latency problem).
            metric = "loss"
            reason = "loss %.0f%%" % loss_for_health
        else:
            metric = "rtt"
            reason = "rtt %.0f ms" % (endpoint["rtt_avg_ms"] or 0)
        worst_hop = {"ttl": None, "host": tcfg["host"], "state": endpoint_state, "kind": "endpoint", "reason": reason, "metric": metric, "tcp_basis": tcp_basis}

    return {
        "id": tcfg["id"],
        "name": tcfg["name"],
        "host": tcfg["host"],
        "engine": tracker.cycle_engine,
        **(
            {
                "engine_status": {
                    "fallback_reason": tracker.fallback_reason,
                    "since": tracker.fallback_since,
                    "detail": tracker.fallback_detail,
                }
            }
            if tracker.fallback_reason and tracker.cycle_engine == "tier0"
            else {}
        ),
        "state": state,
        "raw_state": raw_state,
        # Health split by evidence: the combined state stays
        # conservative (unknown route outranks a healthy endpoint),
        # but the panel needs both halves to explain it.
        "endpoint_state": ep_state,
        # Configured service identity, present even when no TCP
        # measurement exists this cycle (unresolved, starting up).
        "protocol": tcfg.get("protocol") or "icmp",
        "port": tcfg.get("port") if tcfg.get("protocol") == "tcp" else None,
        "route_status": (
            "fresh" if not tracker.route_stale
            else "stale" if any(h["host"] is not None for h in tracker.route)
            else "unavailable"
        ),
        "state_since": tracker.state_since,
        "endpoint": {
            "rtt_avg_ms": endpoint["rtt_avg_ms"],
            "rtt_min_ms": endpoint["rtt_min_ms"],
            "rtt_max_ms": endpoint["rtt_max_ms"],
            "loss_pct": endpoint["loss_pct"],
            "loss_window_pct": window_loss,
            "loss_window_samples": window_sent or None,
            "jitter_ms": endpoint["jitter_ms"],
            "reachable": endpoint["reachable"],
            "error": endpoint.get("error"),
            "name": tracker.names.get(ep_ip) if ep_ip else None,
            **({"tcp": tcp} if tcp else {}),
        },
        "endpoint_ip": tracker.endpoint_ip,
        # The thresholds this cycle's classification actually used
        # (additive): the panel renders the verdict context
        # from THESE values, not from whatever config is loaded by
        # the time it draws — after a threshold edit the live config
        # contradicted the still-current verdict for up to a full
        # cycle. Endpoint values are the
        # effective pair (per-target override applied).
        "thresholds_used": {
            "segment_warn_ms": thr["segment_warn_ms"],
            "segment_crit_ms": thr["segment_crit_ms"],
            "loss_warn_pct": thr["loss_warn_pct"],
            "loss_crit_pct": thr["loss_crit_pct"],
            "endpoint_warn_ms": ep_warn,
            "endpoint_crit_ms": ep_crit,
        },
        "worst_hop": worst_hop,
        "route": {
            "discovered_at": tracker.route_at,
            "age_cycles": tracker.route_age,
            "changed": route_changed,
            "reached": tracker.route_reached,
            "stale": tracker.route_stale,
        },
        "hops": hops_out,
        # The panel displays at most 60; publishing the whole ring
        # (up to history_cycles=500) would exceed the panel's read
        # cap. 120 leaves headroom.
        "history": tracker.history[-120:],
    }


# ---------------------------------------------------------------- io

def write_atomic(path, text):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write(text)
    os.replace(tmp, path)


def read_json_file(path):
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
        return data if isinstance(data, dict) else None
    except (OSError, ValueError):
        return None


def append_line(path, text, cap_bytes=None):
    """Append one line, rotating to a single .1 generation first when
    the file exceeds cap_bytes, so history.jsonl and events.log stay
    bounded (they grow ~450 KB/day at the default cadence)."""
    if cap_bytes:
        try:
            if os.path.getsize(path) > cap_bytes:
                os.replace(path, path + ".1")
        except OSError:
            pass
    with open(path, "a", encoding="utf-8") as fh:
        fh.write(text + "\n")


class Daemon:
    def __init__(self, out_dir):
        self.out_dir = out_dir
        self.state_path = os.path.join(out_dir, "state.json")
        self.history_path = os.path.join(out_dir, "history.jsonl")
        self.events_path = os.path.join(out_dir, "events.log")
        # Config lives in the XDG config dir. Migrate a
        # state-dir config from an older layout on sight.
        os.makedirs(config_dir(), exist_ok=True)
        self.config_path = config_path()
        legacy = os.path.join(out_dir, "config.json")
        if not os.path.exists(self.config_path) and os.path.exists(legacy):
            try:
                with open(legacy, "r", encoding="utf-8") as fh:
                    write_atomic(self.config_path, fh.read())
            except OSError:
                pass
        self.trackers = {}
        self._prev_enabled_ids = set()
        self.cycle = 0
        self.last_bar_state = None
        self._last_cfg = None
        self.last_cycle_ms = None
        self.config_ok = True
        self.config_error = None
        self.config_version = 0
        self._config_fingerprint = None
        self.recent_events = []
        # Tier 1 detection state — mutated only on the main
        # thread (refresh_trippy); worker threads read it and report
        # failures back through their event lists + _trippy_dirty.
        self.trippy = {
            "path": None,
            "identity": None,
            "version": None,
            "version_tuple": None,
            "status": "checking",
            "protocols": {"default": False, "tcp": False},
            "last_smoke_cycle": -100,
            "error": None,
            "smoke_due": True,
        }
        self._trippy_dirty = False

    def load_cfg(self):
        """Load config, preferring the last valid configuration when
        the file is currently broken (a malformed edit must not
        silently swap the user's paths for the defaults)."""
        cfg, ok = load_config(self.config_path)
        if ok:
            self._last_cfg = cfg
            return cfg, True
        if self._last_cfg is not None:
            return self._last_cfg, False
        return cfg, False

    def event(self, kind, detail, target=None):
        entry = {"at": now_iso(), "kind": kind, "target": target, "detail": detail}
        self.recent_events.insert(0, entry)
        del self.recent_events[60:]
        try:
            append_line(self.events_path, json.dumps(entry), cap_bytes=262144)
        except OSError:
            pass

    # ------------------------------------------------ Tier 1 (Trippy)

    def trippy_block(self):
        st = self.trippy
        return {
            "present": st["path"] is not None,
            "caps_ok": bool(st["protocols"].get("default")),
            "status": st["status"],
            "version": st["version"],
            "path": st["path"],
            "protocols": dict(st["protocols"]),
            "error": st["error"],
        }

    def trippy_ready(self, protocol):
        return bool(self.trippy["protocols"].get(protocol))

    def _trippy_smoke(self, path, protocol):
        """Prove the installed binary can actually probe, as this
        user, right now — a getcap listing is only diagnostic; the
        authoritative test executes the binary.
        Loopback target; TCP gets a throwaway listener owned by the
        daemon itself. Returns (ok, (reason, detail)|None)."""
        listener = None
        port = None
        if protocol == "tcp":
            try:
                listener = socket.socket()
                listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                listener.bind(("127.0.0.1", 0))
                listener.listen(1)
                port = listener.getsockname()[1]
            except OSError as exc:
                return False, ("probe_error", "smoke listener: %s" % exc)
        try:
            parsed, err = probe_trippy(
                path, "127.0.0.1", 3, 5,
                "tcp" if protocol == "tcp" else None, port, 15,
            )
        finally:
            if listener is not None:
                listener.close()
        if parsed is not None:
            return True, None
        return False, err

    def refresh_trippy(self, cfg):
        """Detection + capability lifecycle (main thread, once per
        cycle, before workers start). The binary is re-resolved
        every cycle; any identity change — a package upgrade
        replaces the file AND wipes its file capabilities —
        invalidates prior readiness and forces a fresh smoke test.
        A failed smoke retries every 5 cycles and immediately when
        a worker reports a privilege failure (_trippy_dirty)."""
        st = self.trippy
        path = shutil.which("trip")
        if path is None:
            if st["status"] != "missing":
                st.update(
                    path=None, identity=None, version=None,
                    version_tuple=None, status="missing",
                    protocols={"default": False, "tcp": False},
                    error=None, smoke_due=True,
                )
                self.event(
                    "trippy_status", "trippy not installed; Tier 0 active"
                )
            return
        try:
            info = os.stat(path)
            identity = (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns)
        except OSError:
            identity = None
        if identity != st["identity"] or path != st["path"]:
            st["path"] = path
            st["identity"] = identity
            st["protocols"] = {"default": False, "tcp": False}
            st["smoke_due"] = True
            rc, out, _err = run_cmd_full([path, "--version"], 5)
            version = None
            if rc == 0:
                match = re.search(r"(\d+)\.(\d+)\.(\d+)", out or "")
                if match:
                    version = tuple(int(g) for g in match.groups())
            st["version_tuple"] = version
            st["version"] = ".".join(map(str, version)) if version else None
        if (
            st["version_tuple"] is not None
            and st["version_tuple"][:2] != TRIPPY_SUPPORTED
        ):
            if st["status"] != "unsupported_version":
                st["status"] = "unsupported_version"
                st["error"] = "trippy %s (parser pinned to 0.13)" % st["version"]
                self.event(
                    "trippy_status",
                    "trippy %s: unsupported version; Tier 0 active"
                    % st["version"],
                )
            return
        # Which protocols the current config actually needs:
        # a TCP target added after startup — or a TCP smoke that
        # failed while the default protocol stayed ready — must make
        # a smoke due, or protocols.tcp could stay false forever and
        # TCP targets would never leave Tier 0.
        needed = {"default"}
        if any(
            t.get("protocol") == "tcp" and t.get("port") for t in cfg["targets"]
        ):
            needed.add("tcp")
        if st.get("needed_protocols") != needed:
            st["needed_protocols"] = needed
            st["smoke_due"] = True
        due = (
            st["smoke_due"]
            or self._trippy_dirty
            or (
                st["status"] != "ready"
                and self.cycle - st["last_smoke_cycle"] >= 5
            )
            or (
                any(not st["protocols"].get(p, False) for p in needed)
                and self.cycle - st["last_smoke_cycle"] >= 5
            )
        )
        st["smoke_due"] = False
        self._trippy_dirty = False
        if not due:
            return
        st["last_smoke_cycle"] = self.cycle
        ok_default, err_default = self._trippy_smoke(path, "default")
        protocols = {"default": ok_default, "tcp": False}
        err = err_default
        if any(
            t.get("protocol") == "tcp" and t.get("port") for t in cfg["targets"]
        ):
            ok_tcp, err_tcp = self._trippy_smoke(path, "tcp")
            protocols["tcp"] = ok_tcp
            if not ok_tcp and err is None:
                err = err_tcp
        st["protocols"] = protocols
        if ok_default:
            new_status = "ready"
            st["error"] = None
        elif err and err[0] == "privilege_error":
            new_status = "privilege_error"
            st["error"] = err[1]
        else:
            new_status = "probe_error"
            st["error"] = err[1] if err else None
        if new_status != st["status"]:
            st["status"] = new_status
            if new_status == "ready":
                self.event(
                    "trippy_status",
                    "trippy %s ready; Tier 1 active" % st["version"],
                )
            elif new_status == "privilege_error":
                self.event(
                    "trippy_status",
                    "trippy cannot use raw probes (caps missing); "
                    "Tier 0 active",
                )
            else:
                self.event(
                    "trippy_status",
                    "trippy smoke failed (%s); Tier 0 active"
                    % (st["error"] or "unknown"),
                )

    def _persisted_history(self, tid, host_key, limit):
        """The last `limit` history.jsonl entries for one target id
        that were measured against the SAME destination (host_key:
        host|protocol|port), read once per daemon lifetime.
        Rows without a fingerprint predate it and are not trusted —
        an id can be re-pointed while the daemon is stopped."""
        cache = self.__dict__.get("_history_cache")
        if cache is None:
            cache = {}
            path = getattr(self, "history_path", None)
            # The rotated generation first: append_line moves a full
            # history.jsonl to .1, and a restart right after a rotation
            # must still show the chart.
            lines = deque(maxlen=600)
            for gen in ((path + ".1", path) if path else ()):
                try:
                    with open(gen, encoding="utf-8") as fh:
                        lines.extend(fh)
                except (OSError, TypeError):
                    pass
            for line in lines:
                try:
                    row = json.loads(line)
                    when = row["t"]
                    for key, val in (row.get("targets") or {}).items():
                        if isinstance(val, dict):
                            entry = {"t": when, "state": val.get("state"),
                                     "_k": val.get("k")}
                            for field in ("rtt_avg_ms", "loss_pct", "tcp_ms"):
                                entry[field] = val.get(field)
                            cache.setdefault(key, []).append(entry)
                except (ValueError, KeyError, TypeError, AttributeError):
                    continue
            self._history_cache = cache
        rows = [
            {k: v for k, v in e.items() if k != "_k"}
            for e in cache.get(tid, []) if e["_k"] == host_key
        ]
        return rows[-limit:]

    def _rechecks(self):
        """target id -> {since, cycles}: the bounded post-gap recheck
        window. Created lazily so partially constructed
        daemons (tests) work."""
        return self.__dict__.setdefault("rechecks", {})

    def probe_target(self, tcfg, cfg, when):
        """Probe one target (runs in a worker thread). Returns
        (snapshot, [(kind, detail, target_id), ...] events to log)."""
        events = []
        gw_missing = False
        host = tcfg["host"]
        if host == "auto":
            host = default_gateway()
            if host is None:
                # No default route: the path is down, and localhost is
                # not a stand-in for the gateway (probing 127.0.0.1
                # would report a healthy gateway while the machine is
                # disconnected).
                gw_missing = True
                host = "auto"
        # Target identity includes protocol/port:
        # evidence gathered for one service must not survive a
        # service change under the same id. For "auto" targets the
        # key uses the RESOLVED gateway, so a gateway change never
        # inherits the old gateway's route, loss window, damping, or
        # history.
        host_key = "%s|%s|%s" % (
            host,
            tcfg.get("protocol") or "",
            tcfg.get("port") or "",
        )
        tracker = self.trackers.get(tcfg["id"])
        if tracker is not None and tracker.host_key != host_key:
            # The destination changed under the same id (a host edit):
            # the old route, damping, and history belong to the old
            # destination — start clean.
            tracker = None
        if tracker is None:
            tracker = TargetTracker(cfg["history_cycles"])
            tracker.host_key = host_key
            seeded = self.__dict__.setdefault("_seeded", set())
            if tcfg["id"] not in seeded:
                # First tracker for this id since the daemon started:
                # show the persisted history instead of an empty chart
                # after every shell restart. Display only — the
                # dampers and loss window still start from fresh
                # evidence. A later host edit starts clean as before.
                seeded.add(tcfg["id"])
                tracker.history = self._persisted_history(
                    tcfg["id"], host_key, cfg["history_cycles"])
            self.trackers[tcfg["id"]] = tracker
        tracker.history_cycles = cfg["history_cycles"]
        # Suspend gap: cycle counts do not notice wall
        # time passing while the machine slept. A gap far beyond
        # the cycle length (3x, floored at 180 s — outside any
        # scheduling jitter, inside any real suspend) expires
        # the cached evidence before probing: yesterday's route
        # stops posing as current, the loss window and both
        # dampers restart, and discovery is forced this cycle.
        if tracker.last_cycle_at is not None and when:
            try:
                gap_s = (
                    datetime.fromisoformat(when)
                    - datetime.fromisoformat(tracker.last_cycle_at)
                ).total_seconds()
            except ValueError:
                gap_s = 0
            if gap_s > max(3 * cfg["cycle_seconds"], 180):
                tracker.route_stale = True
                tracker.route_age = cfg["tracepath_every_cycles"]
                tracker.loss_samples.clear()
                tracker.damp_ep = _Damp()
                tracker.damp_hop = _Damp()
                tracker.silent_streak = {}
                self._rechecks()[tcfg["id"]] = {"since": when, "cycles": 0}
                events.append(
                    (
                        "evidence_expired",
                        "cached evidence expired after a %.0f min gap"
                        % (gap_s / 60.0),
                        tcfg["id"],
                    )
                )
        tracker.last_cycle_at = when
        if tcfg["host"] == "auto":
            tracker.endpoint_ip = None if gw_missing else host
        else:
            # Re-resolve every cycle: caching the first answer
            # for the tracker's whole life left endpoint_ip pointing
            # at the old address after a DNS change, while tracepath
            # and ping — which resolve per call — already walked the
            # new one. The snapshot then named the stale address as
            # the destination of a route that reached the new one,
            # and the panel drew the real final hop as an intermediate
            # plus an invented destination node.
            # A failed re-resolution keeps the last known address.
            #
            # An address CHANGE expires the old destination's
            # evidence. The cached route was discovered toward the
            # old address, so without a reset the snapshot could name
            # the new address as the destination of a route that
            # reached the old one — reached, not stale, state ok.
            # Replacing the tracker is the
            # host-edit rule applied to a destination that
            # moved under the same name: route, loss window,
            # damping, and history start clean, and the empty route
            # forces rediscovery this cycle.
            #
            # Pool awareness. Resetting on EVERY change fails for
            # rotating services (large DNS and CDN providers), which answer
            # with a different pool member per lookup: the target
            # would be wiped each cycle and never leave unknown.
            # A change is a POOL move — same destination, endpoint
            # evidence stands, only the route rebinds (cleared,
            # forcing rediscovery toward the current address) —
            # when the new address is one the name has used before,
            # or sits in a network range the name has used before
            # (anycast pools live in adjacent ranges), or the name
            # has already shown a large pool (> _SEEN_IP_LIMIT
            # distinct addresses). Anything else is treated as a
            # repoint: full evidence reset. The seen history is a
            # property of the NAME, so it is carried across resets.
            #
            # The classification lives in _classify_move
            # (shared with the Tier 1 adoption path below), and
            # the range/count rules don't apply to local address
            # space — see _is_local.
            resolved = resolve_ip(host)
            if resolved is not None:
                previous = tracker.resolved_ip
                tracker.resolved_ip = resolved
                if previous is None:
                    tracker.seen_ips = [resolved]
                    tracker.endpoint_ip = resolved
                elif resolved != previous:
                    pool, why = _classify_move(tracker, resolved)
                    if pool:
                        tracker.route = []
                        tracker.route_hosts = []
                        tracker.route_sets = []
                        tracker.route_reached = False
                        events.append(
                            (
                                "endpoint_change",
                                "%s -> %s; %s, route rediscovery"
                                % (previous, resolved, why),
                                tcfg["id"],
                            )
                        )
                        tracker.endpoint_ip = resolved
                    else:
                        events.append(
                            (
                                "endpoint_change",
                                "%s -> %s; destination evidence reset"
                                % (previous, resolved),
                                tcfg["id"],
                            )
                        )
                        seen = tracker.seen_ips
                        tracker = TargetTracker(cfg["history_cycles"])
                        tracker.host_key = host_key
                        tracker.resolved_ip = resolved
                        tracker.seen_ips = seen
                        self.trackers[tcfg["id"]] = tracker
                        tracker.endpoint_ip = resolved
                else:
                    tracker.endpoint_ip = resolved

        def _route_event(nhops, added, removed):
            detail = "route changed (%d hop%s)" % (
                nhops, "" if nhops == 1 else "s")
            diff = []
            if added:
                diff.append("+" + " +".join(added[:3]))
            if removed:
                diff.append("-" + " -".join(removed[:3]))
            if diff:
                detail += ": " + " ".join(diff)
            events.append(("route_change", detail, tcfg["id"]))

        route_changed = False
        fresh_route = False
        tracker.t1_fresh = False
        tracker.cycle_engine = "tier0"
        if not gw_missing:
            # Tier 0 probes bind to the cycle's selected numeric
            # destination: tracepath, ping, and the TCP
            # check each resolving the hostname on their own could
            # return evidence for different addresses in the same
            # cycle (round-robin DNS), recreating the route/endpoint
            # mismatch the endpoint_ip tracking exists to prevent.
            # Tier 1 needs no binding — its route and target_ip
            # arrive in the same Trippy report.
            #
            # Dest may be None — a hostname target whose
            # resolution has never succeeded has no numeric
            # destination yet. Falling back to the hostname here
            # would unbind the cycle: each tool would resolve
            # independently, and the route and samples those cycles
            # accumulate would later be attributed, untouched, to
            # whatever address the daemon's resolver first
            # established. With no numeric destination, Tier 1 may
            # still run (its report can establish one via the
            # adoption below); Tier 0 probing waits, and the cycle
            # publishes an honest unknown.
            dest = tracker.endpoint_ip
            # ---- Tier 1 attempt: one bounded Trippy batch.
            # A validated batch is this cycle's route AND its
            # per-hop measurements; any failure degrades THIS target
            # to Tier 0 for THIS cycle and backs off 5 cycles.
            proto = (
                "tcp"
                if (tcfg.get("protocol") == "tcp" and tcfg.get("port"))
                else "default"
            )
            if self.trippy_ready(proto) and self.cycle >= tracker.fallback_until:
                parsed, err = probe_trippy(
                    self.trippy["path"],
                    host,
                    cfg["trippy_report_cycles"],
                    cfg["max_ttl"],
                    "tcp" if proto == "tcp" else None,
                    tcfg.get("port"),
                    max(20, int(cfg["trippy_report_cycles"] * 2.5)),
                )
                if parsed is not None:
                    route, obs, reached = trippy_route(parsed)
                    if not route:
                        parsed = None
                        err = ("empty_report", "report had no usable hops")
                    elif not any(h["recv"] > 0 for h in parsed["hops"]):
                        # A report whose every hop received nothing
                        # carries no route measurement at all — the
                        # Tier 1 twin of the all-silent Tier 0 trace.
                        # Hosts may be known from earlier
                        # reports, but nobody answered THIS one, so
                        # it is not discovery: fall back like any
                        # other failed report. A destination-only
                        # response still counts (recv > 0 there).
                        parsed = None
                        err = (
                            "silent_report",
                            "report hops received no replies",
                        )
                if parsed is not None:
                    tip = parsed["target_ip"]
                    if tip and tip != dest:
                        if dest is None:
                            # First establishment via Trippy:
                            # no destination evidence
                            # exists yet — Tier 0 never probed
                            # unbound — so there is nothing to
                            # classify or expire. Adopt exactly
                            # like a first DNS resolution.
                            tracker.seen_ips = [tip]
                            tracker.resolved_ip = tip
                            tracker.endpoint_ip = tip
                            dest = tip
                        else:
                            # Trippy resolves the hostname
                            # itself, independently of the daemon's
                            # resolver — its report can name a
                            # different pool member than the dest this
                            # cycle selected. Probing the earlier dest
                            # would publish one address's route beside
                            # another address's endpoint evidence, so
                            # adopt the reported address BEFORE the endpoint
                            # probes: classify the move exactly like a
                            # DNS change and rebind dest, so every
                            # measurement in a cycle belongs to one
                            # numeric destination.
                            pool, why = _classify_move(tracker, tip)
                            events.append(
                                (
                                    "endpoint_change",
                                    "%s -> %s; %s"
                                    % (
                                        dest,
                                        tip,
                                        why if pool
                                        else "destination evidence reset",
                                    ),
                                    tcfg["id"],
                                )
                            )
                            if not pool:
                                seen = tracker.seen_ips
                                tracker = TargetTracker(
                                    cfg["history_cycles"])
                                tracker.host_key = host_key
                                tracker.seen_ips = seen
                                self.trackers[tcfg["id"]] = tracker
                            tracker.resolved_ip = tip
                            tracker.endpoint_ip = tip
                            dest = tip
                    elif tip:
                        tracker.endpoint_ip = tip
                    route_changed, added, removed = tracker.note_discovery(
                        route, when, reached
                    )
                    fresh_route = True
                    tracker.t1_fresh = True
                    tracker.t1_obs = obs
                    tracker.engine = "tier1"
                    tracker.cycle_engine = "tier1"
                    if tracker.fallback_reason:
                        events.append(
                            (
                                "engine_recovered",
                                "tier0 -> tier1: validated report completed",
                                tcfg["id"],
                            )
                        )
                        tracker.fallback_reason = None
                        tracker.fallback_since = None
                        tracker.fallback_detail = None
                    if route_changed:
                        _route_event(len(route), added, removed)
                else:
                    reason, detail = err
                    tracker.fallback_until = self.cycle + 5
                    tracker.fallback_reason = reason
                    tracker.fallback_since = when
                    tracker.fallback_detail = engine_error_summary(
                        reason, detail)
                    events.append(
                        (
                            "engine_fallback",
                            "tier1 -> tier0: %s; %s" % (reason, detail),
                            tcfg["id"],
                        )
                    )
                    if reason == "privilege_error":
                        # Executable-wide: have the main thread
                        # re-smoke before the next cycle.
                        self._trippy_dirty = True
            # ---- Tier 0 route: skipped when Tier 1 just delivered.
            if not tracker.t1_fresh:
                need_route = (
                    not tracker.route
                    or tracker.route_age >= cfg["tracepath_every_cycles"]
                    # An engine transition forces fresh Tier 0
                    # discovery: a Tier 1 route is never reused as
                    # the Tier 0 cache.
                    or tracker.engine == "tier1"
                )
                if dest is None:
                    # No numeric destination yet: no
                    # Tier 0 discovery this cycle, and any cached
                    # route is stale, not current.
                    tracker.route_stale = True
                    tracker.route_age += 1
                elif need_route:
                    hops, reached = probe_tracepath(dest, cfg["max_ttl"])
                    if hops and any(h.get("host") is not None for h in hops):
                        route_changed, added, removed = tracker.note_discovery(
                            hops, when, reached
                        )
                        fresh_route = True
                        tracker.engine = "tier0"
                        tracker.t1_obs = {}
                        if route_changed:
                            _route_event(len(hops), added, removed)
                    else:
                        # Discovery failed — including output whose
                        # every hop is silent: an all-"no reply" trace
                        # is a nonempty list but contains no route
                        # measurement at all, so it takes this path
                        # too. Keep the topology for display
                        # but stop treating its measurements as
                        # current evidence. Marked stale even
                        # with NO cached route: a target whose
                        # discovery has never succeeded has no route
                        # evidence at all — it must read unknown,
                        # never self-confirm "ok".
                        tracker.route_stale = True
                        tracker.route_age += 1
                else:
                    tracker.route_age += 1

            all_ips = [h["host"] for h in tracker.route]
            for h in tracker.route:
                all_ips.extend(h.get("hosts") or [])
            tracker.ensure_names(all_ips + [host])
            if dest is None:
                # Unbound cycle: no endpoint measurement
                # exists. The error string routes classification to
                # unknown (a probe that could not run), never down
                # (a measurement of unreachability) — and it
                # surfaces as the snapshot's reason.
                endpoint = {
                    "reachable": False,
                    "rtt_avg_ms": None,
                    "rtt_min_ms": None,
                    "rtt_max_ms": None,
                    "loss_pct": None,
                    "jitter_ms": None,
                    "error": "destination unresolved",
                    "sent": None,
                    "received": None,
                }
                tcp = None
            else:
                endpoint = probe_ping(
                    dest, cfg["ping_count"], cfg["ping_timeout_s"])
                if endpoint.get("sent") is not None:
                    tracker.loss_samples.append(
                        (endpoint["sent"], endpoint["received"] or 0)
                    )
                tcp = None
                if tcfg.get("protocol") == "tcp" and tcfg.get("port"):
                    tcp = probe_tcp(
                        dest, tcfg["port"], cfg["ping_timeout_s"])
        else:
            # Not probed this cycle (no gateway): no current route
            # evidence either — stale regardless of cache.
            tracker.route_stale = True
            endpoint = {
                "reachable": False,
                "rtt_avg_ms": None,
                "rtt_min_ms": None,
                "rtt_max_ms": None,
                "loss_pct": None,
                "jitter_ms": None,
                "error": None,
                "sent": None,
                "received": None,
            }
            tcp = None
        before = tracker.state
        snap = build_target_snapshot(
            tcfg, tracker, endpoint, cfg, route_changed, tcp,
            fresh_route=fresh_route, gw_missing=gw_missing,
        )
        # Recheck window: after a long sampling gap the path
        # reads "rechecking" for at most 3 cycles — then whatever
        # the evidence says (stale route, unknown) stands on its own.
        rc = self._rechecks().get(tcfg["id"])
        if rc is not None:
            rc["cycles"] += 1
            if (snap["state"] != "unknown" and snap["route_status"] == "fresh") \
                    or rc["cycles"] > 3:
                self._rechecks().pop(tcfg["id"], None)
            else:
                snap["recheck"] = {"since": rc["since"], "cycles": rc["cycles"]}
        if snap["state"] != before:
            events.append(
                (
                    "state_change",
                    "%s -> %s (%s)"
                    % (
                        before,
                        snap["state"],
                        (snap["worst_hop"] or {}).get("reason", "endpoint"),
                    ),
                    tcfg["id"],
                )
            )
        tracker.push_history(
            {
                "t": when,
                "state": snap["state"],
                "rtt_avg_ms": endpoint["rtt_avg_ms"],
                "loss_pct": endpoint["loss_pct"],
                "tcp_ms": tcp["connect_ms"] if tcp else None,
                "engine": tracker.cycle_engine,
            }
        )
        snap["history"] = tracker.history[-120:]
        # Stamp the FINAL tracker: destination-change
        # handling above can replace the tracker object mid-cycle
        # (DNS repoint, Trippy adoption), and a replacement is
        # born with last_cycle_at unset — the suspend
        # expiry then silently skipped its first post-sleep
        # cycle. The local `tracker` is
        # the object every branch rebinds, so stamping it here
        # covers all replacement paths.
        tracker.last_cycle_at = when
        return snap, events

    def _reset_resumed_trackers(self, enabled_ids):
        """A target that was disabled (or absent) last cycle and is
        enabled now starts clean: while disabled its tracker
        is never visited, so route age, dampers, and loss samples
        freeze in place — resuming them would publish arbitrarily old
        evidence as current. Same treatment as a host change."""
        for tid in enabled_ids - self._prev_enabled_ids:
            self.trackers.pop(tid, None)
        self._prev_enabled_ids = set(enabled_ids)

    def _probe_guarded(self, tcfg, cfg, when):
        """Containment: one target's unexpected probe failure must
        never abort the whole snapshot. A crashed probe publishes an
        honest unknown for that target only."""
        try:
            return self.probe_target(tcfg, cfg, when)
        except Exception as exc:  # containment boundary
            snap = {
                "id": tcfg["id"],
                "name": tcfg["name"],
                "host": tcfg["host"],
                "engine": "tier0",
                "state": "unknown",
                "raw_state": "unknown",
                "state_since": now_iso(),
                "endpoint": {
                    "rtt_avg_ms": None,
                    "rtt_min_ms": None,
                    "rtt_max_ms": None,
                    "loss_pct": None,
                    "loss_window_pct": None,
                    "loss_window_samples": None,
                    "jitter_ms": None,
                    "reachable": False,
                    "error": "probe failed: %s" % exc,
                },
                "endpoint_ip": None,
                "worst_hop": None,
                "route": {
                    "discovered_at": None,
                    "age_cycles": 0,
                    "changed": False,
                    "reached": False,
                    "stale": True,
                },
                "hops": [],
                "history": [],
            }
            return snap, [
                (
                    "probe_error",
                    "%s: %s" % (type(exc).__name__, exc),
                    tcfg["id"],
                )
            ]

    def publish_warmup(self):
        """Replace any stale snapshot at startup with an honest
        'probing' one so the panel never shows old data as live.
        Each path carries its previous measurement under
        `previous` (time-stamped, never as live state) when the old
        snapshot measured the same destination, and the config
        status is the real one."""
        cfg, ok = self.load_cfg()
        prev = read_json_file(self.state_path)
        prev_at = prev.get("updated_at") if isinstance(prev, dict) else None
        prev_by_id = {}
        if isinstance(prev, dict):
            for pt in prev.get("targets") or []:
                if isinstance(pt, dict) and pt.get("id"):
                    prev_by_id[pt["id"]] = pt

        def previous_for(t):
            pt = prev_by_id.get(t["id"])
            if not pt or pt.get("host") != t["host"]:
                return None
            if (pt.get("protocol") or "icmp") != (t.get("protocol") or "icmp"):
                return None
            if pt.get("port") != t.get("port"):
                return None
            # A path the old snapshot measured — a live cycle, or one
            # that finished during a first cycle — is the evidence; a
            # restart during warm-up passes the older one on.
            fresh = {
                "at": prev_at,
                "state": pt.get("state"),
                "endpoint": pt.get("endpoint"),
                "worst_hop": pt.get("worst_hop"),
            }
            if pt.get("state") not in (None, "unknown"):
                return fresh
            # Measured but not yet confirmed: an older confirmed
            # reading says more; otherwise the unconfirmed one, dated.
            if pt.get("previous"):
                return pt["previous"]
            return fresh if pt.get("hops") and not pt.get("pending") else None

        targets = [
            {
                "id": t["id"],
                "name": t["name"],
                "host": t["host"],
                "engine": "tier0",
                "state": "unknown",
                "raw_state": "unknown",
                "state_since": now_iso(),
                "endpoint": {
                    "rtt_avg_ms": None,
                    "rtt_min_ms": None,
                    "rtt_max_ms": None,
                    "loss_pct": None,
                    "loss_window_pct": None,
                    "loss_window_samples": None,
                    "jitter_ms": None,
                    "reachable": False,
                    "error": None,
                },
                "endpoint_ip": None,
                "worst_hop": None,
                "route": {
                    "discovered_at": None,
                    "age_cycles": 0,
                    "changed": False,
                    "reached": False,
                    "stale": False,
                },
                "hops": [],
                "history": [],
                "protocol": t.get("protocol") or "icmp",
                "port": t.get("port"),
                "previous": previous_for(t),
                # A placeholder, not a measurement: progress
                # publishes replace it path by path.
                "pending": True,
            }
            for t in cfg["targets"]
            if t["enabled"]
        ]
        self._warmup = {t["id"]: t for t in targets}
        # Previous confirmed readings ride along until each path
        # publishes a confirmed state of its own.
        self._carry = {t["id"]: t["previous"] for t in targets if t["previous"]}
        snapshot = {
            "version": SCHEMA_VERSION,
            "source": "tier0-live",
            "updated_at": now_iso(),
            "cycle": 0,
            "bar_state": "unknown",
            "daemon": {
                "engine_default": "tier0",
                "trippy": {
                    "present": False,
                    "caps_ok": False,
                    "status": "checking",
                    "version": None,
                    "path": None,
                    "protocols": {"default": False, "tcp": False},
                    "error": None,
                },
                "config_ok": ok,
                "config_error": None if ok else self._config_error_text(),
                "config_version": self.config_version,
                "cycle_seconds": cfg["cycle_seconds"],
            },
            "targets": targets,
            "events": [],
            "progress": {"done": 0, "total": len(targets)},
            "started_at": now_iso(),
        }
        self._warmup_snapshot = snapshot
        try:
            write_atomic(self.state_path, json.dumps(snapshot, indent=1) + "\n")
        except OSError:
            pass

    def _config_error_text(self):
        """What a broken config.json means right now: the last
        valid configuration when there is one, defaults otherwise."""
        return ("config.json invalid; keeping last valid config"
                if self._last_cfg is not None
                else "config.json invalid; using defaults")

    def _with_previous(self, snap):
        """Attach the carried previous reading to a path still
        confirming; a confirmed state retires it."""
        carry = self.__dict__.setdefault("_carry", {})
        tid = snap.get("id")
        if snap.get("state") not in (None, "unknown"):
            carry.pop(tid, None)
            return snap
        if tid in carry:
            snap = dict(snap, previous=carry[tid])
        return snap

    def _publish_progress(self, enabled, done):
        """First cycle only: publish each path as it finishes
        instead of holding every result until the slowest trace is
        done. Unfinished paths keep their warm-up entry; cycle stays
        0 and nothing is written to history."""
        base = self.__dict__.get("_warmup_snapshot")
        warm = self.__dict__.get("_warmup") or {}
        if not base:
            return
        snap = dict(base)
        snap["targets"] = [
            self._with_previous(done[t["id"]][0]) if t["id"] in done
            else warm.get(t["id"])
            for t in enabled
            if t["id"] in done or t["id"] in warm
        ]
        snap["progress"] = {"done": len(done), "total": len(enabled)}
        # Publishing is the liveness signal the panel's staleness
        # check reads; started_at still dates the warm-up.
        snap["updated_at"] = now_iso()
        try:
            write_atomic(self.state_path,
                         json.dumps(snap, separators=(",", ":")) + "\n")
        except OSError:
            pass

    def run_cycle(self):
        cycle_started = time.monotonic()
        cfg, ok = self.load_cfg()
        if ok and not self.config_ok:
            self.event("config", "config.json valid again")
        elif not ok and self.config_ok:
            self.event(
                "config_error",
                "config.json invalid; keeping last valid config"
                if self._last_cfg is not None
                else "config.json invalid; using defaults",
            )
        self.config_ok = ok
        self.config_error = None if ok else self._config_error_text()
        fingerprint = json.dumps(cfg, sort_keys=True)
        if self._config_fingerprint is None:
            self._config_fingerprint = fingerprint
        elif fingerprint != self._config_fingerprint:
            self._config_fingerprint = fingerprint
            self.config_version += 1
        self.cycle += 1
        when = now_iso()
        self.refresh_trippy(cfg)

        enabled = [t for t in cfg["targets"] if t["enabled"]]
        self._reset_resumed_trackers({t["id"] for t in enabled})
        snapshots = []
        history_line = {"t": when, "targets": {}}
        if enabled:
            done = {}
            with ThreadPoolExecutor(max_workers=min(4, len(enabled))) as pool:
                futures = {
                    pool.submit(self._probe_guarded, t, cfg, when): t["id"]
                    for t in enabled
                }
                for fut in as_completed(futures):
                    done[futures[fut]] = fut.result()
                    if self.cycle == 1 and len(done) < len(enabled):
                        self._publish_progress(enabled, done)
            # Config order, whatever order the probes finished in.
            results = [done[t["id"]] for t in enabled]
        else:
            results = []
        for snap, events in results:
            snap = self._with_previous(snap)
            snapshots.append(snap)
            for kind, detail, target_id in events:
                self.event(kind, detail, target_id)
            history_line["targets"][snap["id"]] = {
                "state": snap["state"],
                "rtt_avg_ms": snap["endpoint"]["rtt_avg_ms"],
                "loss_pct": snap["endpoint"]["loss_pct"],
                "tcp_ms": (snap["endpoint"].get("tcp") or {}).get("connect_ms"),
                "k": getattr(self.trackers.get(snap["id"]), "host_key", None),
            }

        bar_state = aggregate_bar_state([s["state"] for s in snapshots])

        snapshot = {
            "version": SCHEMA_VERSION,
            "source": (
                "tier1-live"
                if any(s["engine"] == "tier1" for s in snapshots)
                else "tier0-live"
            ),
            "updated_at": when,
            "cycle": self.cycle,
            "bar_state": bar_state,
            "daemon": {
                "engine_default": (
                    "tier1" if self.trippy_ready("default") else "tier0"
                ),
                "trippy": self.trippy_block(),
                "config_ok": self.config_ok,
                "config_error": self.config_error,
                "config_version": self.config_version,
                "cycle_seconds": cfg["cycle_seconds"],
            },
            "targets": snapshots,
            "events": list(self.recent_events),
        }
        self.last_cycle_ms = int((time.monotonic() - cycle_started) * 1000)
        snapshot["daemon"]["cycle_ms"] = self.last_cycle_ms
        fake = read_json_file(os.path.join(self.out_dir, "fake.json"))
        if fake:
            for key, value in fake.items():
                snapshot[key] = value
        write_atomic(self.state_path, json.dumps(snapshot, separators=(",", ":")) + "\n")
        try:
            append_line(self.history_path, json.dumps(history_line), cap_bytes=1000000)
        except OSError:
            pass
        if self.last_bar_state is not None and bar_state != self.last_bar_state:
            self.event("bar_state", "%s -> %s" % (self.last_bar_state, bar_state))
        self.last_bar_state = bar_state
        return cfg["cycle_seconds"]


def deep_merge(base, patch):
    """Merge patch onto base: dicts recurse, everything else replaces."""
    if isinstance(base, dict) and isinstance(patch, dict):
        out = dict(base)
        for key, value in patch.items():
            out[key] = deep_merge(base.get(key), value)
        return out
    return patch


# Target fields normalization owns outright. apply_config's
# unknown-key preservation must never restore these from a raw
# entry: normalization may have omitted one deliberately (an
# out-of-range port, a malformed override), and resurrecting
# the raw value would write back exactly what was rejected.
_KNOWN_TARGET_KEYS = frozenset(
    {"id", "name", "host", "enabled", "protocol", "port", "thresholds"}
)


def apply_config(patch_text):
    """The panel's write path: parse the JSON patch (sent on stdin by
    the panel, or given as an argument), merge onto the current config
    file (unknown keys preserved so panel-owned prefs and future fields
    survive), normalize/clamp via
    the same rules the daemon loads with, and write atomically.
    Exit 0 = written, 2 = unparseable input (nothing written)."""
    try:
        patch = json.loads(patch_text)
    except ValueError:
        return 2
    if not isinstance(patch, dict):
        return 2
    path = config_path()
    current = read_json_file(path)
    merged = deep_merge(current if isinstance(current, dict) else {}, patch)
    sources = []
    normalized = normalize_config(merged, sources)
    out = dict(normalized)
    for key, value in merged.items():
        if key not in out:
            out[key] = value  # panel-owned / future keys pass through
    # Preserve unknown keys inside target objects — paired with
    # their own raw entry via the correspondence normalize_config
    # recorded, and only for keys outside the known target
    # schema. Pairing by stored id instead would collapse
    # duplicates and could copy service settings (protocol/port/
    # thresholds) from one target into another, or resurrect
    # values normalization rejected.
    raw_targets = merged.get("targets")
    if isinstance(raw_targets, list) and len(sources) == len(out["targets"]):
        for entry, src_i in zip(out["targets"], sources):
            raw = raw_targets[src_i]
            if isinstance(raw, dict):
                for key, value in raw.items():
                    if key not in entry and key not in _KNOWN_TARGET_KEYS:
                        entry[key] = value
    os.makedirs(config_dir(), exist_ok=True)
    write_atomic(path, json.dumps(out, indent=1) + "\n")
    return 0


def export_incident(out_dir):
    """Bundle the evidence for an ISP dispute into one JSON file: the
    current snapshot, the config, the recent history tail, and the
    Tier 0 limits stated up front so nobody over-reads the data."""
    state = read_json_file(os.path.join(out_dir, "state.json"))
    config = read_json_file(config_path())
    history_tail = []
    try:
        with open(os.path.join(out_dir, "history.jsonl"), encoding="utf-8") as fh:
            lines = fh.readlines()[-200:]
        history_tail = [json.loads(line) for line in lines if line.strip()]
    except (OSError, ValueError):
        history_tail = []
    engines = {}
    if isinstance(state, dict):
        for t in state.get("targets") or []:
            if isinstance(t, dict):
                engines[t.get("name") or t.get("id")] = t.get("engine", "tier0")
    engine_note = (
        ", ".join("%s=%s" % kv for kv in sorted(engines.items()))
        or "no targets in snapshot"
    )
    bundle = {
        "tool": "pathwatch incident export",
        "exported_at": now_iso(),
        "limits": (
            "Evidence engines by target: %s. Tier 0: endpoint "
            "latency/loss from ping; per-hop segment latency "
            "estimates from tracepath; per-hop packet loss is NOT "
            "measured and no hop is blamed for loss. Tier 1 "
            "(Trippy): per-hop loss and RTT distribution are "
            "measured; a hop is charged only with forward-confirmed "
            "loss (loss that persists to the destination in the "
            "same report). Silent hops are routers that do not "
            "answer probes." % engine_note
        ),
        "config": config,
        "state": state,
        "history_tail": history_tail,
    }
    path = os.path.join(out_dir, "incident-export.json")
    write_atomic(path, json.dumps(bundle, indent=1) + "\n")
    return path


_UNSET = object()


def _mtime(path):
    try:
        return os.stat(path).st_mtime_ns
    except OSError:
        return None


def should_exit(parent_pid, script_path=__file__):
    """True once the process that started the daemon is gone, or the
    plugin has been removed from disk, so a shell killed hard never
    leaves an orphan daemon probing after `omarchy plugin remove`."""
    if parent_pid is not None and os.getppid() != parent_pid:
        return True
    return not os.path.exists(script_path)


def sleep_until_due_or_config_change(cfg_path, seconds, poll=1.0,
                                     settle=1.0, clock=time.monotonic,
                                     sleep=time.sleep, seen=_UNSET,
                                     stop=lambda: False):
    """Sleep out the cycle, but start the next one early when
    config.json changes, so a deleted or added path shows up in the
    panel within seconds rather than up to a whole interval later. `seen` is the
    config revision the finished cycle consumed — captured BEFORE it
    ran, so a save made while probing still wakes the daemon at once.
    `settle` lets a multi-step write finish first. Returns True when
    woken by a change."""
    if seen is _UNSET:
        seen = _mtime(cfg_path)
    if _mtime(cfg_path) != seen:
        sleep(settle)
        return True
    deadline = clock() + seconds
    while True:
        left = deadline - clock()
        if left <= 0:
            return False
        sleep(min(poll, left))
        if stop():
            return False
        now = _mtime(cfg_path)
        if now != seen:
            sleep(settle)
            return True


def main(argv=None):
    # Who started us, read before anything else so an early shell
    # exit is still noticed.
    parent = os.getppid()
    parser = argparse.ArgumentParser(description="Pathwatch probe daemon")
    parser.add_argument("--once", action="store_true", help="run one cycle and exit")
    parser.add_argument(
        "--apply-config",
        metavar="JSON",
        help="merge a JSON config patch into config.json and exit "
             "('-' reads it as one line from stdin)",
    )
    parser.add_argument(
        "--export-incident",
        action="store_true",
        help="write an incident evidence bundle to the state dir and exit",
    )
    args = parser.parse_args(argv)

    if args.apply_config is not None:
        # "-" reads the patch as one line on stdin, so the
        # config never appears in the process list.
        if args.apply_config == "-":
            return apply_config(sys.stdin.readline())
        return apply_config(args.apply_config)

    if args.export_incident:
        out_dir = state_dir()
        os.makedirs(out_dir, exist_ok=True)
        print(export_incident(out_dir))
        return 0

    out_dir = state_dir()
    os.makedirs(out_dir, exist_ok=True)
    daemon = Daemon(out_dir)

    if args.once:
        daemon.run_cycle()
        return 0

    lock_path = os.path.join(out_dir, "daemon.lock")
    lock_fh = open(lock_path, "w", encoding="utf-8")
    try:
        fcntl.flock(lock_fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        print("pathwatchd: already running", file=sys.stderr)
        return 1
    lock_fh.write(str(os.getpid()))
    lock_fh.flush()

    daemon.event("daemon", "pathwatchd started (tier0)")
    daemon.publish_warmup()
    stop = lambda: should_exit(parent)
    while True:
        if stop():
            return 0
        # Schedule against a per-cycle deadline so the real period is
        # the configured interval, not interval + probe time.
        # An overrun just shortens the sleep — no catch-up bursts.
        started = time.monotonic()
        # The config revision this cycle reads; a save during the
        # cycle is newer and wakes the next one early.
        cfg_seen = _mtime(daemon.config_path)
        try:
            interval = daemon.run_cycle()
        except Exception as exc:  # a bad cycle must never kill the daemon
            print("pathwatchd: cycle failed: %s" % exc, file=sys.stderr)
            interval = 60
        elapsed = time.monotonic() - started
        sleep_until_due_or_config_change(
            daemon.config_path, max(5.0, float(interval) - elapsed),
            seen=cfg_seen, stop=stop)


if __name__ == "__main__":
    sys.exit(main())
