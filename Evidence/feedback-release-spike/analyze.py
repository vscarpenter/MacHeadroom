#!/usr/bin/env python3
"""Builds the Phase 0 memory gap table from one run.sh capture.

Reads the probe's process and app dumps plus top's output from out/ and
replays GroupingEngine's rules over them. Prints Markdown: one gap table
per edition with each gap split by cause, the processes each candidate
grouping rule would recover, and the checks behind both tolerances.

The replay mirrors SystemHeadroom/Grouping/GroupingEngine.swift as of
1.6.0 (18). If the engine changes, change `resolve_group` to match.

Tested on Linux against synthetic captures only (selftest.py). It
hasn't read a real capture yet.
"""

import argparse
import os
import re
import sys
import unicodedata
from collections import defaultdict

BROWSERS = {
    "com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox",
    "company.thebrowser.Browser", "com.microsoft.edgemac", "com.brave.Browser",
    "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "com.kagi.kagimacOS",
}
ELECTRON_MARKER = "Contents/Frameworks/Electron Framework.framework"
UNIT = {"B": 1, "K": 1024, "M": 1024 ** 2, "G": 1024 ** 3, "T": 1024 ** 4}


class Process:
    def __init__(self, fields):
        (self.pid, self.ppid, self.uid) = (int(fields[0]), int(fields[1]), int(fields[2]))
        self.comm = fields[3]
        self.name32 = fields[4]
        self.responsible = int(fields[5])
        self.coalition = int(fields[6])
        self.rss = int(fields[7])
        self.footprint = int(fields[8])
        # proc_pidpath and NSRunningApplication may spell an accented
        # path with different Unicode forms, so both sides are normalized.
        self.path = unicodedata.normalize("NFC", fields[10]) if len(fields) > 10 else ""
        self.jetsam = -1  # filled from the dump's jetsam lines


class App:
    def __init__(self, fields):
        self.pid = int(fields[0])
        self.policy = int(fields[1])
        self.bundle_id = fields[2] or None
        self.name = fields[3] or "Unknown"
        self.bundle_path = unicodedata.normalize("NFC", fields[4]) if len(fields) > 4 else ""

    @property
    def group_key(self):
        return self.bundle_id or f"pid:{self.pid}"


def read_tagged(path, tag):
    rows = []
    if not os.path.exists(path):
        return rows
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            parts = line.rstrip("\n").split("\t")
            if parts[0] == tag:
                rows.append(parts[1:])
    return rows


WARNINGS = []  # problems with the capture itself, printed at the top of the report


def sandbox_header(path):
    """The container id the probe printed at the top of a dump, or None."""
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            if line.startswith("# pid=") and "sandboxContainerEnv=" in line:
                return line.split("sandboxContainerEnv=", 1)[1].strip()
    return None


def check_sandbox_state(folder):
    """Each dump says which sandbox state produced it. Warn when that is wrong or missing."""
    for name, wants_sandbox in (("table-control.tsv", False), ("apps-control.tsv", False),
                                ("table-sandbox.tsv", True), ("apps-sandbox.tsv", True)):
        path = os.path.join(folder, name)
        if not os.path.exists(path):
            continue
        header = sandbox_header(path)
        if header is None:
            WARNINGS.append(f"{name} carries no sandbox proof line, so its sandbox state is unproven.")
        elif wants_sandbox and header == "(unset)":
            WARNINGS.append(f"{name} came from a process with no sandbox container. "
                            "Its numbers are not sandboxed numbers.")
        elif not wants_sandbox and header != "(unset)":
            WARNINGS.append(f"{name} came from a sandboxed process (container {header}). "
                            "Its numbers are not unsandboxed numbers.")


def check_oracle(capture):
    """top is the oracle. Without it the fallback is the number under test, so say so."""
    if not capture.control:
        return
    if not capture.top_after and not capture.top_before:
        WARNINGS.append("Neither top capture could be read, so every oracle value below is the "
                        "probe's own footprint. The Direct table's Metric column is zero by construction.")
        return
    priced = sum(1 for pid in capture.control if pid in capture.top_after or pid in capture.top_before)
    if priced * 2 < len(capture.control):
        WARNINGS.append(f"top printed a line for only {priced} of {len(capture.control)} processes. "
                        "The rest fall back to the probe's own footprint or have no oracle value.")


def read_processes(path):
    table = {}
    dropped = 0
    for fields in read_tagged(path, "row"):
        try:
            process = Process(fields)
        except (ValueError, IndexError):
            dropped += 1
            continue
        table.setdefault(process.pid, process)
    if dropped:
        WARNINGS.append(f"{dropped} unreadable row lines in {os.path.basename(path)}. "
                        "Those processes are missing from every total.")
    for fields in read_tagged(path, "jetsam"):
        try:
            pid, jetsam = int(fields[0]), int(fields[1])
        except (ValueError, IndexError):
            continue
        if pid in table:
            table[pid].jetsam = jetsam
    return table


def read_routes(path):
    """pid -> footprint bytes by route (rusage, task name port, ledger); -1 is a failure."""
    routes = {}
    for fields in read_tagged(path, "route"):
        try:
            values = tuple(int(value) for value in fields[1:4])
            if len(values) == 3:
                routes[int(fields[0])] = values
        except (ValueError, IndexError):
            continue
    return routes


def read_coalitions(path):
    """resource coalition id -> the kernel's own footprint sum, where readable."""
    sums = {}
    for fields in read_tagged(path, "coalition"):
        try:
            sums[int(fields[0])] = int(fields[1])
        except (ValueError, IndexError):
            continue
    return sums


def read_apps(path):
    apps = {}
    for fields in read_tagged(path, "app"):
        try:
            app = App(fields)
        except (ValueError, IndexError):
            continue
        if app.pid > 0:
            apps.setdefault(app.pid, app)  # first entry wins, as in metadataTable
    return apps


TOP_ROW = re.compile(r"^\s*(\d+)\S*\s+(\d+(?:\.\d+)?)([BKMGT])[+-]?(?:\s|$)")


def read_top(path):
    """pid -> (bytes, resolution in bytes). top prints whole units."""
    values = {}
    if not os.path.exists(path):
        return values
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            match = TOP_ROW.match(line)
            if match:
                unit = UNIT[match.group(3)]
                values[int(match.group(1))] = (int(float(match.group(2)) * unit), unit)
    return values


PS_ROW = re.compile(r"^\s*(\d+)\s+(\d+)(?:\s|$)")


def read_ps_rss(path):
    """pid -> resident bytes from `ps -axo pid=,rss=,comm=`. ps prints KiB."""
    values = {}
    if not os.path.exists(path):
        return values
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            match = PS_ROW.match(line)
            if match:
                values[int(match.group(1))] = int(match.group(2)) * 1024
    return values


def captured_uid(folder):
    """The uid run.sh recorded in environment.txt, or None."""
    try:
        with open(os.path.join(folder, "environment.txt"), encoding="utf-8", errors="replace") as handle:
            for line in handle:
                if line.startswith("uid "):
                    return int(line.split()[1])
    except (OSError, ValueError, IndexError):
        pass
    return None


def read_electron(folder):
    """Bundle paths run.sh found an Electron framework in, or None if it recorded none."""
    path = os.path.join(folder, "electron-apps.txt")
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8", errors="replace") as handle:
        return {unicodedata.normalize("NFC", line.rstrip("\n")) for line in handle if line.strip()}


def read_pressure_line(path):
    """The memory pressure line run.sh recorded next to the snapshot."""
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            if line.startswith("pressure level"):
                return line.strip()
    return None


def within_tolerance(ours, oracle, fraction=0.05, floor=0):
    """The plan's tolerance: within 5% of the oracle, or within the floor in bytes."""
    return abs(oracle - ours) <= max(oracle * fraction, floor)


def strip_helper(name):
    index = name.find(" Helper")
    return name[:index] if index >= 0 else None


def resolve_group(process, visible, metadata):
    """GroupingEngine.resolveIdentity, rule for rule. Returns (key, rule)."""
    if process.pid in metadata:
        return metadata[process.pid].group_key, "direct"

    current, seen = process.pid, set()
    while current in visible and current not in seen:
        seen.add(current)
        parent = visible[current].ppid
        if parent in metadata:
            return metadata[parent].group_key, "ancestry"
        current = parent

    stripped = strip_helper(process.comm)
    if stripped is not None:
        for app in metadata.values():
            if app.name == stripped:
                return app.group_key, "helper-name"
        return f"name:{stripped}", "helper-name-unmatched"
    return f"pid:{process.pid}", "standalone"


def engine_groups(table, metadata, own_uid, needs_footprint):
    """What one edition groups. Mirrors ProcessTableSampler's filters."""
    visible = {
        pid: process for pid, process in table.items()
        if process.uid == own_uid and process.rss >= 0
        and (not needs_footprint or process.footprint > 0)
    }
    groups = defaultdict(dict)
    for pid, process in visible.items():
        key, rule = resolve_group(process, visible, metadata)
        groups[key][pid] = rule
    return visible, groups


def children_index(table):
    index = defaultdict(list)
    for process in table.values():
        index[process.ppid].append(process.pid)
    return index


def oracle_members(app, table, apps, children):
    """Every process that belongs to the app, with the rule that says so.

    Three independent signals, then their descendants: the process macOS
    holds the app responsible for, an executable inside the app's bundle,
    and a parent chain that leads to the app. Another regular app is never
    a member, whoever launched it.
    """
    other_apps = {pid for pid, other in apps.items() if other.policy == 0 and pid != app.pid}
    members = {app.pid: "main"}
    prefix = app.bundle_path.rstrip("/") + "/" if app.bundle_path else None
    for pid, process in table.items():
        if pid in other_apps or pid in members:
            continue
        if process.responsible == app.pid:
            members[pid] = "responsible"
        elif prefix and process.path.startswith(prefix):
            members[pid] = "bundle-path"
    queue = list(members)
    while queue:
        for child in children.get(queue.pop(), []):
            if child not in members and child not in other_apps and child in table:
                members[child] = "descendant"
                queue.append(child)
    return members


def megabytes(value):
    return f"{value / 1024 ** 2:,.0f}"


def signed_megabytes(value):
    return f"{value / 1024 ** 2:+,.0f}"


def percent(part, whole):
    return f"{part / whole * 100:+.1f}%" if whole else "n/a"


class Capture:
    def __init__(self, folder, own_uid):
        self.control = read_processes(os.path.join(folder, "table-control.tsv"))
        self.sandbox = read_processes(os.path.join(folder, "table-sandbox.tsv"))
        self.root = read_processes(os.path.join(folder, "table-root.tsv"))
        self.apps_control = read_apps(os.path.join(folder, "apps-control.tsv"))
        self.apps_sandbox = read_apps(os.path.join(folder, "apps-sandbox.tsv"))
        self.top_before = read_top(os.path.join(folder, "top-before.txt"))
        self.top_after = read_top(os.path.join(folder, "top-after.txt"))
        self.ps_rss = read_ps_rss(os.path.join(folder, "ps-rss.txt"))
        self.pressure = read_pressure_line(os.path.join(folder, "memory-state.txt"))
        self.routes_control = read_routes(os.path.join(folder, "table-control.tsv"))
        self.routes_sandbox = read_routes(os.path.join(folder, "table-sandbox.tsv"))
        self.coalitions_control = read_coalitions(os.path.join(folder, "table-control.tsv"))
        self.coalitions_sandbox = read_coalitions(os.path.join(folder, "table-sandbox.tsv"))
        self.electron = read_electron(folder)
        self.own_uid = own_uid
        self.children = children_index(self.control)
        check_sandbox_state(folder)
        check_oracle(self)

    def oracle_bytes(self, pid):
        """Activity Monitor's Memory column for one pid, or None."""
        if pid in self.top_after:
            return self.top_after[pid][0]
        if pid in self.top_before:
            return self.top_before[pid][0]
        for table in (self.root, self.control):
            if pid in table and table[pid].footprint > 0:
                return table[pid].footprint
        return None

    def oracle_is_fallback(self, pid):
        """True when this pid's oracle value is the probe's own footprint, not top's."""
        return (pid not in self.top_after and pid not in self.top_before
                and self.oracle_bytes(pid) is not None)


def is_electron(app, capture):
    if not app.bundle_path:
        return False
    if capture.electron is not None:  # recorded on the Mac that took the capture
        return app.bundle_path in capture.electron
    return os.path.isdir(os.path.join(app.bundle_path, ELECTRON_MARKER))


def choose_apps(capture, requested, limit=5):
    regular = [app for app in capture.apps_control.values() if app.policy == 0]
    if requested:
        wanted = [name.strip().lower() for name in requested.split(",") if name.strip()]
        running = {app.name.lower() for app in regular}
        for name in wanted:
            if name not in running:
                WARNINGS.append(f"No running regular app is named \"{name}\", so it has no row.")
        return [app for app in regular if app.name.lower() in wanted]

    def total(app):
        members = oracle_members(app, capture.control, capture.apps_control, capture.children)
        return sum(capture.oracle_bytes(pid) or 0 for pid in members)

    ranked = sorted(regular, key=total, reverse=True)
    chosen = []
    browser = next((app for app in ranked if app.bundle_id in BROWSERS), None)
    electron = next((app for app in ranked if is_electron(app, capture)), None)
    for app in (browser, electron):
        if app and app not in chosen:
            chosen.append(app)
    for app in ranked:
        if len(chosen) >= limit:
            break
        if app not in chosen:
            chosen.append(app)
    return chosen


def split_gap(app, members, capture, table, metadata, needs_footprint):
    """Our number, the oracle's, and the gap split so the parts sum exactly.

    Membership comes from the unsandboxed dump, and the sandboxed dump is
    taken seconds later. A member that exited in between, or a helper that
    started in between, is timing. Each gets its own bucket, so neither
    passes as a sandbox result or a grouping result.
    """
    visible, groups = engine_groups(table, metadata, capture.own_uid, needs_footprint)
    key = metadata[app.pid].group_key if app.pid in metadata else f"pid:{app.pid}"
    grouped = groups.get(key, {})

    def ours(pid):
        process = table[pid]
        return process.footprint if needs_footprint else process.rss

    # A member with no oracle value can't be compared, so it leaves both sides.
    unpriced = {pid for pid in members if capture.oracle_bytes(pid) is None}
    result = {
        "ours": sum(ours(pid) for pid in grouped if pid not in unpriced),
        "oracle": 0, "metric": 0, "missed": 0, "unseen": 0, "gone": 0, "extra": 0, "born": 0,
        "unknown": len(unpriced), "fallback": 0,
        "missed_pids": [], "unseen_pids": [], "gone_pids": [], "extra_pids": [], "born_pids": [],
    }
    for pid in members:
        if pid in unpriced:
            continue
        truth = capture.oracle_bytes(pid)
        result["oracle"] += truth
        result["fallback"] += 1 if capture.oracle_is_fallback(pid) else 0
        same_user = pid in capture.control and capture.control[pid].uid == capture.own_uid
        if pid in grouped:
            result["metric"] += truth - ours(pid)
        elif pid in visible:
            result["missed"] += truth
            result["missed_pids"].append(pid)
        elif pid not in table and same_user:
            result["gone"] += truth  # in the first dump, absent from this one
            result["gone_pids"].append(pid)
        else:
            result["unseen"] += truth
            result["unseen_pids"].append(pid)
    for pid in grouped:
        if pid in members:
            continue
        if pid in capture.control:
            result["extra"] += ours(pid)
            result["extra_pids"].append(pid)
        else:
            result["born"] += ours(pid)  # started after the first dump
            result["born_pids"].append(pid)
    result["gap"] = result["oracle"] - result["ours"]
    return result, groups


def display_name_host(listed, apps):
    """The regular app whose name is the longest prefix of a listed helper's name.

    WebKit names its helpers "<host> Web Content", "<host> Networking",
    and so on, so the host's name followed by a space starts the helper's.
    The longest match keeps "Safari Technology Preview" from losing its
    helpers to "Safari".
    """
    best = None
    for other in apps.values():
        if other.policy != 0 or other.pid == listed.pid:
            continue
        if listed.name.startswith(other.name + " "):
            if best is None or len(other.name) > len(best.name):
                best = other
    return best


def rule_totals(app, capture):
    """Bytes each candidate grouping signal would attribute to the app."""
    table = capture.control
    main = table.get(app.pid)
    prefix = app.bundle_path.rstrip("/") + "/" if app.bundle_path else None
    sets = {
        "parent chain only": set(), "bundle path": set(),
        "responsible pid": set(), "resource coalition": set(),
        "jetsam coalition": set(), "display name": {app.pid},
    }
    for pid, listed in capture.apps_control.items():
        if listed.policy != 0 and pid in table:
            host = display_name_host(listed, capture.apps_control)
            if host is not None and host.pid == app.pid:
                sets["display name"].add(pid)
    queue = [app.pid]
    while queue:
        pid = queue.pop()
        if pid in sets["parent chain only"]:
            continue
        sets["parent chain only"].add(pid)
        queue.extend(capture.children.get(pid, []))
    for pid, process in table.items():
        if pid == app.pid or (prefix and process.path.startswith(prefix)):
            sets["bundle path"].add(pid)
        if pid == app.pid or process.responsible == app.pid:
            sets["responsible pid"].add(pid)
        if main and main.coalition > 0 and process.coalition == main.coalition:
            sets["resource coalition"].add(pid)
        if main and main.jetsam > 0 and process.jetsam == main.jetsam:
            sets["jetsam coalition"].add(pid)
    return {
        name: (len(pids), sum(capture.oracle_bytes(pid) or 0 for pid in pids))
        for name, pids in sets.items()
    }


def describe(pid, capture, groups=None):
    process = capture.control.get(pid) or capture.sandbox.get(pid)
    if process is None:
        return f"pid {pid}"
    where = ""
    if groups is not None:
        for key, pids in groups.items():
            if pid in pids:
                where = f", shown under `{key}` by {pids[pid]}"
                break
    truncated = " (name truncated)" if process.name32 and process.name32 != process.comm else ""
    return (f"`{process.comm}`{truncated} pid {pid}, parent {process.ppid}, uid {process.uid}, "
            f"{megabytes(capture.oracle_bytes(pid) or 0)} MB{where}")


def oracle_precision(members, capture):
    """(worst-case rounding of the summed oracle in bytes, processes top prints in G)."""
    rounding, coarse = 0, 0
    for pid in members:
        value = capture.top_after.get(pid) or capture.top_before.get(pid)
        if value:
            rounding += value[1] // 2
            coarse += 1 if value[1] >= UNIT["G"] else 0
    return rounding, coarse


def tolerance_verdict(result, needs_footprint):
    if not needs_footprint:
        return "n/a"
    return "yes" if within_tolerance(result["ours"], result["oracle"], floor=20 * 1024 ** 2) else "NO"


def print_edition(title, apps, capture, table, metadata, needs_footprint):
    print(f"\n## {title}\n")
    print("| App | Ours (MB) | Oracle (MB) | Gap (MB) | Gap | Metric | Grouping misses | "
          "Can't see | Wrongly grouped | Started or exited mid-capture | Within tolerance |")
    print("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |")
    details, mismatches = [], []
    for app in apps:
        members = oracle_members(app, capture.control, capture.apps_control, capture.children)
        result, groups = split_gap(app, members, capture, table, metadata, needs_footprint)
        print(f"| {app.name} | {megabytes(result['ours'])} | {megabytes(result['oracle'])} | "
              f"{signed_megabytes(result['gap'])} | {percent(result['gap'], result['oracle'])} | "
              f"{signed_megabytes(result['metric'])} | {signed_megabytes(result['missed'])} | "
              f"{signed_megabytes(result['unseen'])} | {signed_megabytes(-result['extra'])} | "
              f"{signed_megabytes(result['gone'] - result['born'])} | "
              f"{tolerance_verdict(result, needs_footprint)} |")
        check = (result["metric"] + result["missed"] + result["unseen"] + result["gone"]
                 - result["extra"] - result["born"])
        if check != result["gap"]:
            mismatches.append(f"split mismatch for {app.name}: the causes sum to {check} bytes "
                              f"and the gap is {result['gap']} bytes")
        details.append((app, members, result, groups))
    if mismatches:
        print("\nGap is oracle minus ours. The cause columns should sum to it, and here they don't:")
        for line in mismatches:
            print(f"- {line}")
    else:
        print("\nGap is oracle minus ours. The five cause columns sum to the gap.")
    print("The last cause column is timing: the two dumps are seconds apart, "
          "and helpers start and exit in between.")
    if needs_footprint:
        print("Tolerance is the plan's proposal for Direct: within 5% of the oracle, or within 20 MB.")
    else:
        print("The App Store edition makes no claim against this oracle. "
              "Its tolerance is checked against ps further down.")
    for app, members, result, groups in details:
        print(f"\n### {app.name}: {len(members)} processes in the oracle\n")
        if result["unknown"]:
            print(f"- {result['unknown']} member processes had no oracle value and are left out "
                  "of both columns.")
        if result["fallback"]:
            print(f"- {result['fallback']} member processes took their oracle value from the probe's "
                  "own footprint, because top printed no line for them.")
        rounding, coarse = oracle_precision(members, capture)
        if rounding:
            print(f"- top prints whole units, so the oracle's sum is good to about "
                  f"{megabytes(rounding)} MB either way.")
        if coarse:
            print(f"- {coarse} member processes print in G. top is too coarse for this app. "
                  "Use the footprint(1) file for it.")
        for label, pids in (("Grouping miss", result["missed_pids"]),
                            ("Can't see", result["unseen_pids"]),
                            ("Wrongly grouped", result["extra_pids"]),
                            ("In the first dump, absent from this one", result["gone_pids"]),
                            ("Started after the first dump", result["born_pids"])):
            ranked = sorted(pids, key=lambda pid: capture.oracle_bytes(pid) or 0, reverse=True)
            for pid in ranked[:12]:
                print(f"- {label}: {describe(pid, capture, groups)}, member by {members.get(pid, 'n/a')}")
            if len(ranked) > 12:
                print(f"- {label}: {len(ranked) - 12} more not listed")


def kernel_coalition_sum(app, table, sums):
    main = table.get(app.pid)
    if main is None or main.coalition <= 0 or sums.get(main.coalition, -1) <= 0:
        return "n/a"
    return f"{megabytes(sums[main.coalition])} MB"


def coalition_check(capture):
    """(coalitions compared, coalitions that disagree).

    The probe reads the kernel's sum at a byte offset copied from kernel
    source, and the call returns no size. If a newer kernel moved the
    field, the sum is some other counter. This compares it with the sum
    of the members' own footprints wherever every member is readable.
    """
    members = defaultdict(list)
    for process in capture.control.values():
        if process.coalition > 0:
            members[process.coalition].append(process)
    checked = bad = 0
    for coalition, group in members.items():
        kernel = capture.coalitions_control.get(coalition, -1)
        if kernel <= 0 or any(process.footprint <= 0 for process in group):
            continue
        ours = sum(process.footprint for process in group)
        checked += 1
        if abs(kernel - ours) > max(0.05 * ours, 20 * 1024 ** 2):
            bad += 1
    return checked, bad


def print_coalition_check(capture):
    checked, bad = coalition_check(capture)
    print("\n## Kernel coalition sum against the members' own footprints\n")
    if not checked:
        print("No coalition had a kernel sum and a footprint for every member, so this check is missing.")
        return
    print(f"{checked - bad} of {checked} coalitions agree within 5% or 20 MB.")
    if bad * 2 > checked:
        print("Most disagree. Treat the byte offset as wrong for this kernel and "
              "ignore the kernel sum columns above.")


def name_port_agreement(capture):
    """(pids compared, pids that agree): sandboxed name-port footprint against unsandboxed rusage."""
    pairs = [(capture.routes_control[pid][0], capture.routes_sandbox[pid][1])
             for pid in capture.routes_sandbox
             if pid in capture.routes_control
             and capture.routes_control[pid][0] > 0 and capture.routes_sandbox[pid][1] > 0]
    close = sum(1 for control, sandbox in pairs
                if abs(control - sandbox) <= max(0.05 * control, 5 * 1024 ** 2))
    return len(pairs), close


def print_name_port_agreement(capture):
    print("\n## Name-port footprint in the sandbox against rusage footprint outside it\n")
    compared, close = name_port_agreement(capture)
    if not compared:
        print("The sandboxed dump read no footprint through the task name port, "
              "so there is nothing to compare.")
        return
    print(f"{close} of {compared} processes agree within 5% or 5 MB. "
          "The two dumps are seconds apart, so some drift is expected.")


def print_rules(apps, capture):
    print("\n## What each grouping signal would attribute\n")
    print("Counts and totals use the oracle's bytes, from the unsandboxed dump.")
    print("The last two columns are the kernel's own sum for the app's resource coalition.\n")
    print("| App | Parent chain only | Bundle path | Responsible pid | Resource coalition | "
          "Jetsam coalition | Display name | Kernel sum, unsandboxed | Kernel sum, sandboxed |")
    print("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for app in apps:
        totals = rule_totals(app, capture)
        cells = [f"{count} {'process' if count == 1 else 'processes'}, {megabytes(total)} MB"
                 for count, total in totals.values()]
        cells.append(kernel_coalition_sum(app, capture.control, capture.coalitions_control))
        cells.append(kernel_coalition_sum(app, capture.sandbox, capture.coalitions_sandbox))
        print(f"| {app.name} | " + " | ".join(cells) + " |")


def print_signal_reach(capture):
    """Can the sandboxed build read the signals a grouping fix needs?"""
    print("\n## Grouping signals readable in each run\n")
    print("| Signal | Unsandboxed | Sandboxed |")
    print("| --- | ---: | ---: |")
    for label, test in (
        ("Resident size (`proc_pidinfo`)", lambda p: p.rss >= 0),
        ("Executable path (`proc_pidpath`)", lambda p: bool(p.path)),
        ("31-character name (`proc_name`)", lambda p: bool(p.name32)),
        ("Responsible pid (undeclared call)", lambda p: p.responsible > 0),
        ("Resource coalition (xnu-only flavor)", lambda p: p.coalition > 0),
        ("Jetsam coalition (xnu-only flavor)", lambda p: p.jetsam > 0),
    ):
        cells = []
        for table in (capture.control, capture.sandbox):
            same_user = [p for p in table.values() if p.uid == capture.own_uid]
            cells.append(f"{sum(1 for p in same_user if test(p))} of {len(same_user)}")
        print(f"| {label} | {cells[0]} | {cells[1]} |")
    for index, label in enumerate((
        "Footprint via `proc_pid_rusage`",
        "Footprint via `task_name_for_pid` and `task_info`",
        "Footprint via `ledger()` (undeclared)",
    )):
        for scope, wanted in (("same user", True), ("root and other users", False)):
            cells = []
            for table, routes in ((capture.control, capture.routes_control),
                                  (capture.sandbox, capture.routes_sandbox)):
                chosen = [p for p in table.values() if (p.uid == capture.own_uid) == wanted]
                worked = sum(1 for p in chosen if routes.get(p.pid, (-1, -1, -1))[index] > 0)
                cells.append(f"{worked} of {len(chosen)}")
            print(f"| {label}, {scope} | {cells[0]} | {cells[1]} |")


def print_population(capture):
    table = capture.control
    print("\n## Process population\n")
    print("| Class | Processes | Oracle total (MB) |")
    print("| --- | ---: | ---: |")
    classes = (("Same user", lambda p: p.uid == capture.own_uid),
               ("Root", lambda p: p.uid == 0 and capture.own_uid != 0),
               ("Other users", lambda p: p.uid not in (0, capture.own_uid)))
    for label, test in classes:
        chosen = [p for p in table.values() if test(p)]
        total = sum(capture.oracle_bytes(p.pid) or 0 for p in chosen)
        print(f"| {label} | {len(chosen)} | {megabytes(total)} |")

    truncated = [p for p in table.values()
                 if p.uid == capture.own_uid and p.name32 and p.name32 != p.comm]
    lost_helper = [p for p in truncated if " Helper" in p.name32 and " Helper" not in p.comm]
    print(f"\n- {len(truncated)} same-user processes have a name longer than 16 characters.")
    print(f"- {len(lost_helper)} of them lose the \" Helper\" marker to truncation.")
    apps = capture.apps_control
    print(f"- NSWorkspace lists {len(apps)} running applications, "
          f"{sum(1 for a in apps.values() if a.policy == 0)} of them regular apps.")


def print_oracle_agreement(capture):
    """Does top's mem column agree with the footprint our Direct build reads?"""
    pairs = []
    for pid, process in capture.control.items():
        if process.footprint > 0 and pid in capture.top_after:
            top_value, resolution = capture.top_after[pid]
            pairs.append((abs(top_value - process.footprint), resolution, process.footprint, pid))
    print("\n## Oracle check: top's mem column against `ri_phys_footprint`\n")
    if not pairs:
        print("No process had both values. Check out/top-after.txt.")
        return
    within = sum(1 for difference, resolution, _, _ in pairs if difference <= resolution)
    print(f"- {len(pairs)} processes had both values.")
    print(f"- {within} agree within one unit of top's printed precision.")
    drift = []
    for pid, (after, resolution) in capture.top_after.items():
        if pid in capture.top_before:
            drift.append((abs(after - capture.top_before[pid][0]), resolution, pid))
    moved = sum(1 for difference, resolution, _ in drift if difference > resolution)
    print(f"- {moved} of {len(drift)} processes moved by more than one printed unit "
          "between the two top captures.")
    worst = sorted(pairs, reverse=True)[:5]
    for difference, resolution, footprint, pid in worst:
        print(f"- Largest difference: {describe(pid, capture)}: top differs by "
              f"{megabytes(difference)} MB (top prints to {megabytes(resolution)} MB).")


def resident_agreement(app, capture):
    """(our resident bytes, ps's resident bytes, processes) for the app's own group.

    Both sums cover the same processes, the ones the App Store edition
    groups under the app, so the difference is the metric alone.
    """
    table = capture.sandbox or capture.control
    metadata = capture.apps_sandbox or capture.apps_control
    _, groups = engine_groups(table, metadata, capture.own_uid, False)
    key = metadata[app.pid].group_key if app.pid in metadata else f"pid:{app.pid}"
    pids = [pid for pid in groups.get(key, {}) if pid in capture.ps_rss]
    return (sum(table[pid].rss for pid in pids), sum(capture.ps_rss[pid] for pid in pids), len(pids))


def ps_coverage(capture):
    """(same-user processes ps printed a nonzero size for, same-user processes)."""
    table = capture.sandbox or capture.control
    same_user = [p for p in table.values() if p.uid == capture.own_uid]
    return sum(1 for p in same_user if capture.ps_rss.get(p.pid, 0) > 0), len(same_user)


def print_resident_agreement(apps, capture):
    """The App Store edition's oracle: `pti_resident_size` against `ps -o rss`."""
    print("\n## Resident size check: `pti_resident_size` against `ps -o rss`\n")
    if not capture.ps_rss:
        print("No out/ps-rss.txt found, so this check is missing.")
        return
    covered, total = ps_coverage(capture)
    print(f"ps printed a resident size for {covered} of {total} same-user processes.")
    print("Each row sums the processes the App Store edition groups under the app.")
    print("ps ran a moment after the probe, so some drift is expected.\n")
    print("| App | Processes | Ours (MB) | ps (MB) | Difference | Within 5% |")
    print("| --- | ---: | ---: | ---: | ---: | --- |")
    for app in apps:
        ours, from_ps, count = resident_agreement(app, capture)
        verdict = "n/a" if not count else ("yes" if within_tolerance(ours, from_ps) else "NO")
        print(f"| {app.name} | {count} | {megabytes(ours)} | {megabytes(from_ps)} | "
              f"{percent(ours - from_ps, from_ps)} | {verdict} |")


def metric_direction(capture):
    """Same-user processes with both figures: which metric reads higher."""
    both = [p for p in capture.control.values()
            if p.uid == capture.own_uid and p.rss > 0 and p.footprint > 0]
    higher = [p for p in both if p.rss > p.footprint]
    lower = [p for p in both if p.rss < p.footprint]
    return both, higher, lower


def print_metric_direction(capture):
    both, higher, lower = metric_direction(capture)
    print("\n## Resident size against footprint, process by process\n")
    print(f"- Memory pressure at the snapshot: {capture.pressure or 'not recorded'}.")
    if not both:
        print("- No same-user process had both figures.")
        return
    print(f"- {len(both)} same-user processes had both figures.")
    print(f"- Resident size reads higher for {len(higher)} of them, by "
          f"{megabytes(sum(p.rss - p.footprint for p in higher))} MB in total.")
    print(f"- Resident size reads lower for {len(lower)} of them, by "
          f"{megabytes(sum(p.footprint - p.rss for p in lower))} MB in total.")
    print(f"- Summed over all of them: resident size {megabytes(sum(p.rss for p in both))} MB, "
          f"footprint {megabytes(sum(p.footprint for p in both))} MB.")
    print("- One snapshot shows one pressure level. A second capture under memory "
          "pressure would show whether the direction flips.")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("folder", help="the out/ folder run.sh wrote")
    parser.add_argument("--apps", help="comma-separated app names, instead of the automatic five")
    parser.add_argument("--uid", type=int, default=None,
                        help="the user who ran run.sh (default: the uid in out/environment.txt)")
    parser.add_argument("--list-pids", action="store_true",
                        help="print label<TAB>pids for each chosen app, for footprint(1)")
    arguments = parser.parse_args()

    own_uid = arguments.uid
    if own_uid is None:
        own_uid = captured_uid(arguments.folder)
    if own_uid is None:
        own_uid = os.getuid()
        WARNINGS.append(f"out/environment.txt records no uid, so the analyzer assumed its own ({own_uid}). "
                        "Pass --uid if another account took the capture.")
    capture = Capture(arguments.folder, own_uid)
    if not capture.control or not capture.apps_control:
        sys.exit("No process or app dump found. Run ./run.sh first.")
    apps = choose_apps(capture, arguments.apps)
    if not apps:
        sys.exit("None of the requested apps is running.")

    if arguments.list_pids:
        used = set()
        for app in apps:
            members = oracle_members(app, capture.control, capture.apps_control, capture.children)
            # The label names a file. It must be non-empty and unique.
            label = re.sub(r"[^A-Za-z0-9]+", "-", app.name).strip("-")
            if not label or label in used:
                label = f"{label or 'app'}-pid{app.pid}"
            used.add(label)
            print(label + "\t" + " ".join(str(pid) for pid in sorted(members)))
        for warning in WARNINGS:
            print(f"warning: {warning}", file=sys.stderr)
        return

    print("# Memory gap table\n")
    if WARNINGS:
        print("## Capture warnings\n")
        for warning in WARNINGS:
            print(f"- {warning}")
        print()
    print("Oracle: `top -l 1 -stats pid,mem`, summed over every process that belongs to the app.")
    print("Ours: GroupingEngine's rules replayed over what each edition can read.")
    print_edition("Direct edition (physical footprint)", apps, capture,
                  capture.control, capture.apps_control, needs_footprint=True)
    if capture.sandbox:
        print_edition("App Store edition (resident size)", apps, capture,
                      capture.sandbox, capture.apps_sandbox or capture.apps_control,
                      needs_footprint=False)
        if name_port_agreement(capture)[0]:
            # The sandboxed dump's footprint column holds the name-port value.
            print_edition("App Store edition, if it read footprint through the name port",
                          apps, capture, capture.sandbox,
                          capture.apps_sandbox or capture.apps_control, needs_footprint=True)
    else:
        print("\nNo sandboxed dump found, so the App Store table is missing.")
    print_name_port_agreement(capture)
    print_rules(apps, capture)
    print_coalition_check(capture)
    print_signal_reach(capture)
    print_population(capture)
    print_oracle_agreement(capture)
    print_resident_agreement(apps, capture)
    print_metric_direction(capture)


if __name__ == "__main__":
    main()
