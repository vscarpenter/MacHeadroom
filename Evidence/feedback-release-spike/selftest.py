#!/usr/bin/env python3
"""Checks analyze.py's grouping replay and gap arithmetic on a synthetic capture.

Runs anywhere Python 3 runs. It proves the arithmetic, not the probe:
the capture below is invented to hit each cause once.
"""

import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import analyze  # noqa: E402

MB = 1024 ** 2
UID = 501

# pid, ppid, uid, comm, name32, responsible, coalition, rss MB, footprint MB, path
PROCESSES = [
    (100, 1, UID, "Safari", "Safari", 100, 7, 300, 200, "/Applications/Safari.app/Contents/MacOS/Safari"),
    # An XPC service under launchd that NSWorkspace lists as its own application.
    (110, 1, UID, "com.apple.WebKit", "com.apple.WebKit.WebContent", 100, 7, 150, 400,
     "/System/Library/Frameworks/WebKit.framework/XPCServices/WebContent.xpc/Contents/MacOS/WebContent"),
    # The same service, not listed by NSWorkspace: stands alone.
    (111, 1, UID, "com.apple.WebKit", "com.apple.WebKit.WebContent", 100, 7, 100, 250,
     "/System/Library/Frameworks/WebKit.framework/XPCServices/WebContent.xpc/Contents/MacOS/WebContent"),
    # A root-owned helper: no task info, so neither edition sees it.
    (120, 1, 0, "safarihelperd", "safarihelperd", 100, 7, -1, -1, ""),
    (200, 1, UID, "Slack", "Slack", 200, 9, 200, 150, "/Applications/Slack.app/Contents/MacOS/Slack"),
    (201, 200, UID, "Slack Helper (Re", "Slack Helper (Renderer)", 200, 9, 400, 500,
     "/Applications/Slack.app/Contents/Frameworks/Slack Helper (Renderer).app/Contents/MacOS/Slack Helper (Renderer)"),
    (202, 1, UID, "Slack Helper", "Slack Helper", 200, 9, 90, 100,
     "/Applications/Slack.app/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper"),
    (203, 1, UID, "chrome_crashpad_", "chrome_crashpad_handler", 200, 9, 20, 30,
     "/Applications/Slack.app/Contents/Frameworks/Electron Framework.framework/Helpers/chrome_crashpad_handler"),
    (300, 1, UID, "zsh", "zsh", 300, 11, 5, 4, "/bin/zsh"),
]
PROCESSES_RSS = {row[0]: row[7] for row in PROCESSES}  # pid -> resident MB
JETSAM = {100: 70, 110: 70, 111: 70, 120: 70, 200: 90, 201: 90, 202: 90, 203: 90, 300: 71}
TOP_MB = {100: 200, 110: 400, 111: 250, 120: 50, 200: 150, 201: 500, 202: 100, 203: 30, 300: 4}
APPS = [
    (100, 0, "com.apple.Safari", "Safari", "/Applications/Safari.app"),
    (110, 2, "com.apple.WebKit.WebContent", "Safari Web Content",
     "/System/Library/Frameworks/WebKit.framework/XPCServices/WebContent.xpc"),
    (200, 0, "com.tinyspeck.slackmacgap", "Slack", "/Applications/Slack.app"),
]


def write_capture(folder):
    def table(name, sandboxed):
        with open(os.path.join(folder, name), "w", encoding="utf-8") as handle:
            container = "dev.vinny.spike.fbprobe.sandbox-devid" if sandboxed else "(unset)"
            handle.write(f"# pid=1 sandboxContainerEnv={container}\n")
            for pid, ppid, uid, comm, name32, responsible, coalition, rss, footprint, path in PROCESSES:
                footprint_mb = footprint
                if sandboxed:
                    # Invented: rusage is denied and the name port works for
                    # the user's own processes, so the row carries that value,
                    # as the real probe's row would.
                    responsible, coalition = -1, -1
                    footprint = footprint_mb if uid == UID else -1
                fields = [pid, ppid, uid, comm, name32, responsible, coalition,
                          rss * MB if rss >= 0 else -1, footprint * MB if footprint >= 0 else -1,
                          "0.000000", path]
                handle.write("row\t" + "\t".join(str(field) for field in fields) + "\n")
                # Invented: in the sandbox only the task name port route works.
                rusage = -1 if sandboxed else fields[8]
                name_port = footprint_mb * MB if uid == UID else -1
                handle.write(f"route\t{pid}\t{rusage}\t{name_port}\t-1\n")
                # Invented: an extension (pid 111) has its own resource
                # coalition in real life; here every Safari process shares
                # jetsam coalition 70 and zsh sits alone in 71.
                jetsam = -1 if sandboxed else JETSAM.get(pid, -1)
                handle.write(f"jetsam\t{pid}\t{jetsam}\n")
            handle.write(f"coalition\t7\t{900 * MB}\tOK\n")
            handle.write(f"coalition\t9\t{780 * MB}\tOK\n")   # matches Slack's four processes
            handle.write(f"coalition\t11\t{500 * MB}\tOK\n")  # invented: far from zsh's 4 MB

    table("table-control.tsv", sandboxed=False)
    table("table-sandbox.tsv", sandboxed=True)
    for name in ("apps-control.tsv", "apps-sandbox.tsv"):
        with open(os.path.join(folder, name), "w", encoding="utf-8") as handle:
            container = "dev.vinny.spike.fbprobe.sandbox-devid" if "sandbox" in name else "(unset)"
            handle.write(f"# pid=1 sandboxContainerEnv={container}\n")
            for pid, policy, bundle_id, app_name, bundle_path in APPS:
                handle.write(f"app\t{pid}\t{policy}\t{bundle_id}\t{app_name}\t{bundle_path}\t\n")
    with open(os.path.join(folder, "ps-rss.txt"), "w", encoding="utf-8") as handle:
        for pid, _, uid, comm, *_rest in PROCESSES:
            rss = PROCESSES_RSS[pid]
            if rss >= 0:  # ps reports 2% above the probe for every process
                handle.write(f"{pid:>5} {int(rss * 1024 * 1.02):>8} /path with spaces/{comm}\n")
    with open(os.path.join(folder, "environment.txt"), "w", encoding="utf-8") as handle:
        handle.write(f"captured 2026-12-10 12:00:00 CST\nuid {UID}\n")
    with open(os.path.join(folder, "memory-state.txt"), "w", encoding="utf-8") as handle:
        handle.write("captured 2026-12-10 12:00:00 CST\n")
        handle.write("pressure level (1 normal, 2 warning, 4 critical): 1\n")
    for name in ("top-before.txt", "top-after.txt"):
        with open(os.path.join(folder, name), "w", encoding="utf-8") as handle:
            handle.write("Processes: 9 total\n\nPID    MEM    COMMAND\n")
            for pid, megabytes in TOP_MB.items():
                handle.write(f"{pid:<6} {megabytes}M   name\n")


def expect(label, actual, expected):
    if actual != expected:
        sys.exit(f"FAIL {label}: got {actual}, expected {expected}")
    print(f"ok   {label}")


def append(folder, name, text):
    with open(os.path.join(folder, name), "a", encoding="utf-8") as handle:
        handle.write(text)


def process_row(pid, ppid, comm, rss_mb, footprint_mb, path="/Applications/Slack.app/x"):
    footprint = footprint_mb * MB if footprint_mb >= 0 else -1
    return (f"row\t{pid}\t{ppid}\t{UID}\t{comm}\t{comm}\t-1\t-1\t{rss_mb * MB}\t{footprint}"
            f"\t0.000000\t{path}\n")


def run_report(folder, *extra):
    return subprocess.run([sys.executable, "-B", os.path.join(HERE, "analyze.py"), folder, *extra],
                          capture_output=True, text=True, check=False)


def timing_and_bad_input():
    """Processes that start or exit between the two dumps, and input the parser must survive."""
    with tempfile.TemporaryDirectory() as folder:
        write_capture(folder)
        # A member with no oracle value: unreadable footprint, absent from top.
        append(folder, "table-control.tsv", process_row(204, 200, "Slack Helper (GP", 64, -1))
        append(folder, "table-sandbox.tsv", process_row(204, 200, "Slack Helper (GP", 64, -1))
        # A helper that started after the first dump.
        append(folder, "table-sandbox.tsv", process_row(205, 200, "Slack Helper", 80, 80))
        append(folder, "top-after.txt", "205    80M    name\n")
        # A member that exited before the second dump.
        path = os.path.join(folder, "table-sandbox.tsv")
        with open(path, encoding="utf-8") as handle:
            kept = [line for line in handle if not line.startswith("row\t202\t")]
        with open(path, "w", encoding="utf-8") as handle:
            handle.writelines(kept)
        # A route line that lost a field, an app with no ASCII in its name,
        # and the Electron list run.sh records on the Mac.
        append(folder, "table-control.tsv", "route\t300\t4194304\n")
        append(folder, "apps-control.tsv", "app\t300\t0\t\t\u65e5\u672c\t/Applications/Nihon.app\t\n")
        append(folder, "electron-apps.txt", "/Applications/Slack.app\n")

        analyze.WARNINGS.clear()
        capture = analyze.Capture(folder, UID)
        apps = {app.name: app for app in analyze.choose_apps(capture, "Safari,Slack,Nope")}
        expect("a requested app that isn't running is called out",
               any('named "nope"' in warning for warning in analyze.WARNINGS), True)
        members = analyze.oracle_members(
            apps["Slack"], capture.control, capture.apps_control, capture.children)
        raw, _ = analyze.split_gap(apps["Slack"], members, capture, capture.sandbox,
                                   capture.apps_sandbox, False)
        store = {key: (value // MB if isinstance(value, int) else value) for key, value in raw.items()}
        expect("a member with no oracle value leaves both sides", (raw["unknown"], store["oracle"]), (1, 780))
        expect("Slack App Store ours without that member", store["ours"], 680)
        expect("a helper that started mid-capture is timing, not a grouping error",
               (store["born"], store["extra"]), (80, 0))
        expect("a member that exited mid-capture is timing, not a sandbox limit",
               (store["gone"], store["unseen"]), (100, 0))
        expect("the six parts still sum to the gap",
               store["metric"] + store["missed"] + store["unseen"] + store["gone"]
               - store["extra"] - store["born"], store["gap"])
        expect("the Electron list from the Mac decides",
               (analyze.is_electron(apps["Slack"], capture), analyze.is_electron(apps["Safari"], capture)),
               (True, False))

        report = run_report(folder, "--apps", "Safari,Slack")
        expect("report survives a short route line", report.returncode, 0)
        expect("report reads the uid from environment.txt", "| Slack | 680 | 780 |" in report.stdout, True)
        expect("report still has no split mismatch", "split mismatch" in report.stdout, False)
        expect("report lists the late helper", "Started after the first dump" in report.stdout, True)
        listing = run_report(folder, "--apps", "\u65e5\u672c", "--list-pids")
        expect("an app with no ASCII in its name still gets a file label",
               listing.stdout.splitlines()[0], "app-pid300\t300")

        # top's output unreadable: the fallback is the number under test.
        for name in ("top-before.txt", "top-after.txt"):
            with open(os.path.join(folder, name), "w", encoding="utf-8") as handle:
                handle.write("top: unrecognized option\n")
        analyze.WARNINGS.clear()
        capture = analyze.Capture(folder, UID)
        expect("an unreadable top capture is flagged",
               any("Neither top capture could be read" in warning for warning in analyze.WARNINGS), True)
        members = analyze.oracle_members(
            apps["Safari"], capture.control, capture.apps_control, capture.children)
        raw, _ = analyze.split_gap(apps["Safari"], members, capture, capture.control,
                                   capture.apps_control, True)
        expect("oracle values that came from the probe are counted", raw["fallback"], 3)
        analyze.WARNINGS.clear()


def main():
    with tempfile.TemporaryDirectory() as folder:
        write_capture(folder)
        capture = analyze.Capture(folder, UID)
        apps = {app.name: app for app in analyze.choose_apps(capture, "Safari,Slack")}
        expect("chosen apps", sorted(apps), ["Safari", "Slack"])

        def split(name, table, metadata, needs_footprint):
            members = analyze.oracle_members(
                apps[name], capture.control, capture.apps_control, capture.children)
            result, _ = analyze.split_gap(apps[name], members, capture, table, metadata, needs_footprint)
            return {key: (value // MB if isinstance(value, int) else value)
                    for key, value in result.items()}

        def split_raw(name):
            members = analyze.oracle_members(
                apps[name], capture.control, capture.apps_control, capture.children)
            return analyze.split_gap(apps[name], members, capture, capture.control,
                                     capture.apps_control, True)[0]

        direct = split("Safari", capture.control, capture.apps_control, True)
        expect("Safari Direct ours", direct["ours"], 200)
        expect("Safari Direct oracle", direct["oracle"], 900)
        expect("Safari Direct metric", direct["metric"], 0)
        expect("Safari Direct grouping misses", direct["missed"], 650)
        expect("Safari Direct can't see", direct["unseen"], 50)

        store = split("Safari", capture.sandbox, capture.apps_sandbox, False)
        expect("Safari App Store ours", store["ours"], 300)
        expect("Safari App Store metric", store["metric"], -100)
        expect("Safari App Store gap", store["gap"], 600)
        expect("Safari App Store parts sum to gap",
               store["metric"] + store["missed"] + store["unseen"] + store["gone"]
               - store["extra"] - store["born"], store["gap"])

        slack = split("Slack", capture.control, capture.apps_control, True)
        expect("Slack Direct ours (ancestry and helper-name rules)", slack["ours"], 750)
        expect("Slack Direct grouping misses (crashpad under launchd)", slack["missed"], 30)

        rules = analyze.rule_totals(apps["Safari"], capture)
        expect("Safari parent chain finds only itself", rules["parent chain only"][0], 1)
        expect("Safari responsible pid finds four", rules["responsible pid"][0], 4)
        expect("Safari jetsam coalition finds four", rules["jetsam coalition"][0], 4)
        expect("Safari jetsam coalition megabytes", rules["jetsam coalition"][1] // MB, 900)
        expect("Sandboxed dump carries no jetsam id",
               sum(1 for process in capture.sandbox.values() if process.jetsam > 0), 0)
        expect("Safari display name finds itself and the listed helper", rules["display name"][0], 2)
        expect("Safari display name megabytes", rules["display name"][1] // MB, 600)
        expect("Kernel coalition sum, unsandboxed",
               analyze.kernel_coalition_sum(apps["Safari"], capture.control, capture.coalitions_control),
               "900 MB")
        expect("Name port route counted in the sandboxed dump",
               sum(1 for route in capture.routes_sandbox.values() if route[1] > 0), 8)
        expect("Name port values agree with rusage for all eight", analyze.name_port_agreement(capture), (8, 8))
        expect("Coalition check: two compared, one disagrees", analyze.coalition_check(capture), (2, 1))
        expect("A good capture raises no warning", analyze.WARNINGS, [])
        via_port = split("Safari", capture.sandbox, capture.apps_sandbox, True)
        expect("Safari through the name port matches Direct's figure", via_port["ours"], direct["ours"])

        ours, from_ps, count = analyze.resident_agreement(apps["Slack"], capture)
        expect("Slack resident group has three processes", count, 3)
        expect("ps covers every same-user process", analyze.ps_coverage(capture), (8, 8))
        expect("Slack resident megabytes, ours", ours // MB, 690)
        expect("Slack resident megabytes, ps", from_ps // MB, 703)
        expect("Slack resident within 5% of ps", analyze.within_tolerance(ours, from_ps), True)
        both, higher, lower = analyze.metric_direction(capture)
        expect("processes with both figures", len(both), 8)
        expect("resident size reads higher", len(higher), 3)
        expect("resident size reads lower", len(lower), 5)
        expect("pressure line read", capture.pressure,
               "pressure level (1 normal, 2 warning, 4 critical): 1")
        expect("Direct tolerance fails on a 78% gap",
               analyze.tolerance_verdict(split_raw("Safari"), True), "NO")
        expect("20 MB floor passes a small app",
               analyze.within_tolerance(30 * MB, 45 * MB, floor=20 * MB), True)

        members = analyze.oracle_members(
            apps["Safari"], capture.control, capture.apps_control, capture.children)
        expect("top rounding over Safari's four processes, in bytes",
               analyze.oracle_precision(members, capture), (4 * MB // 2, 0))

        report = subprocess.run(
            [sys.executable, os.path.join(HERE, "analyze.py"), folder,
             "--uid", str(UID), "--apps", "Safari,Slack"],
            capture_output=True, text=True, check=False)
        expect("report exits cleanly", report.returncode, 0)
        expect("report has the name-port edition table",
               "if it read footprint through the name port" in report.stdout, True)
        expect("report has no capture warnings", "Capture warnings" in report.stdout, False)

        # A swapped or unproven dump must be called out.
        with open(os.path.join(folder, "table-sandbox.tsv"), encoding="utf-8") as handle:
            lines = handle.read().splitlines(keepends=True)
        with open(os.path.join(folder, "table-sandbox.tsv"), "w", encoding="utf-8") as handle:
            handle.write("# pid=1 sandboxContainerEnv=(unset)\n")
            handle.writelines(lines[1:])
            handle.write("row\t999\tnot-a-number\n")
        analyze.WARNINGS.clear()
        analyze.Capture(folder, UID)
        expect("an unsandboxed dump in the sandbox slot is flagged",
               any("not sandboxed numbers" in warning for warning in analyze.WARNINGS), True)
        expect("an unreadable row is counted",
               any("1 unreadable row" in warning for warning in analyze.WARNINGS), True)
        expect("report has no split mismatch", "split mismatch" in report.stdout, False)
        listing = subprocess.run(
            [sys.executable, os.path.join(HERE, "analyze.py"), folder,
             "--uid", str(UID), "--apps", "Safari,Slack", "--list-pids"],
            capture_output=True, text=True, check=False)
        expect("pid listing", listing.stdout.splitlines()[0], "Safari\t100 110 111 120")
    timing_and_bad_input()
    print("All analyzer checks passed.")


if __name__ == "__main__":
    main()
