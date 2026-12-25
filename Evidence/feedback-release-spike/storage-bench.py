#!/usr/bin/env python3
"""Measures the History store the plan proposes: size on disk and query time.

Builds 30 days of one-minute rows with invented but plausible values, in
the schema from question 12 of docs/feedback-release-plan.md. It also
builds the per-app table from question 15. Run it anywhere Python 3 runs:

    python3 storage-bench.py [work-folder]

File sizes follow from SQLite's format, so they should match across
machines. Timings belong to the machine that ran it. The insert timing
includes Python's own row building, so read it as an upper bound.
"""

import math
import os
import random
import sqlite3
import sys
import tempfile
import time

NOW = 1796860800           # a fixed time, so every run builds the same rows
MINUTES = 30 * 24 * 60     # 43,200 rows
APPS_PER_MINUTE = 14       # two top-10 lists share about six apps

SCHEMA = """
CREATE TABLE minute (
  ts            INTEGER PRIMARY KEY,   -- start of the minute, Unix seconds, UTC
  samples       INTEGER NOT NULL,      -- samples folded into this row
  cpu_avg       INTEGER,               -- hundredths of a percent of machine capacity
  cpu_peak      INTEGER,
  mem_avg       INTEGER,               -- KiB in use
  mem_peak      INTEGER,
  swap_avg      INTEGER,               -- KiB
  swap_peak     INTEGER,
  gpu_avg       INTEGER,               -- hundredths of a percent
  gpu_peak      INTEGER,
  cpu_temp_avg  INTEGER,               -- tenths of a degree Celsius, NULL when unread
  cpu_temp_peak INTEGER,
  gpu_temp_avg  INTEGER,
  gpu_temp_peak INTEGER,
  temp_source   INTEGER,               -- 0 none, 1 key table, 2 prefix rule, 3 HID labels, 4 one chip value
  thermal_peak  INTEGER,               -- 0 nominal to 3 critical
  pressure_peak INTEGER                -- 1 normal, 2 warning, 4 critical
);
"""
REAL_COLUMNS = ("cpu_avg", "cpu_peak", "gpu_avg", "gpu_peak",
                "cpu_temp_avg", "cpu_temp_peak", "gpu_temp_avg", "gpu_temp_peak")
INSERT = "INSERT OR REPLACE INTO minute VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)"
BUCKETS = ("SELECT ts/{b}*{b} AS bucket, SUM(cpu_avg*samples)*1.0/SUM(samples), MAX(cpu_peak), "
           "SUM(mem_avg*samples)*1.0/SUM(samples), MAX(mem_peak), MAX(swap_peak), "
           "MAX(cpu_temp_peak), MAX(gpu_temp_peak), MAX(thermal_peak), COUNT(*) "
           "FROM minute WHERE ts >= ? GROUP BY bucket ORDER BY bucket")


def real_schema():
    schema = SCHEMA
    for column in REAL_COLUMNS:
        schema = schema.replace(f"{column:<13} INTEGER", f"{column:<13} REAL")
    return schema


def row(index, real):
    ts = NOW - (MINUTES - index) * 60
    day = (index % 1440) / 1440
    cpu = max(0.2, 12 + 10 * math.sin(day * 6.283) + random.gauss(0, 4))
    peak = min(100, cpu + abs(random.gauss(8, 6)))
    mem = int((22 + 6 * math.sin(day * 6.283 + 1) + random.gauss(0, .5)) * 1024 * 1024)
    swap = int(max(0, random.gauss(1.5, 1)) * 1024 * 1024)
    gpu = max(0, random.gauss(4, 5))
    gpu_peak = min(100, gpu + abs(random.gauss(5, 8)))
    cpu_temp = 44 + cpu * 0.35 + random.gauss(0, .6)
    cpu_temp_peak = cpu_temp + abs(random.gauss(1.5, 1))
    gpu_temp = cpu_temp - 2 + random.gauss(0, .5)
    gpu_temp_peak = gpu_temp + abs(random.gauss(1, 1))
    if real:
        return (ts, 6, cpu, peak, mem, mem + 300000, swap, swap + 1000, gpu, gpu_peak,
                cpu_temp, cpu_temp_peak, gpu_temp, gpu_temp_peak, 1, 0, 1)
    return (ts, 6, int(cpu * 100), int(peak * 100), mem, mem + 300000, swap, swap + 1000,
            int(gpu * 100), int(gpu_peak * 100), int(cpu_temp * 10), int(cpu_temp_peak * 10),
            int(gpu_temp * 10), int(gpu_temp_peak * 10), 1, 0, 1)


def remove(path):
    for suffix in ("", "-wal", "-shm"):
        if os.path.exists(path + suffix):
            os.remove(path + suffix)


def build(path, schema, real, row_by_row, pragmas=()):
    """Returns (file bytes, peak write-ahead log bytes, seconds)."""
    remove(path)
    random.seed(7)
    db = sqlite3.connect(path, isolation_level=None)
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA synchronous=NORMAL")
    for pragma in pragmas:
        db.execute(pragma)
    db.executescript(schema)
    peak_log = 0
    started = time.perf_counter()
    if row_by_row:
        for index in range(MINUTES):
            db.execute(INSERT, row(index, real))
            if index % 50 == 0:
                peak_log = max(peak_log, os.path.getsize(path + "-wal"))
    else:
        db.execute("BEGIN")
        db.executemany(INSERT, (row(index, real) for index in range(MINUTES)))
        db.execute("COMMIT")
    elapsed = time.perf_counter() - started
    if os.path.exists(path + "-wal"):
        peak_log = max(peak_log, os.path.getsize(path + "-wal"))
    db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    db.close()
    return os.path.getsize(path), peak_log, elapsed


def log_bytes_per_day(path):
    """Bytes one day of one-row commits appends to the write-ahead log.

    Starts from a 30-day file and switches automatic checkpoints off, so
    the log's size at the end is everything the day wrote to it.
    """
    build(path, SCHEMA, real=False, row_by_row=False)
    db = sqlite3.connect(path, isolation_level=None)
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA synchronous=NORMAL")
    db.execute("PRAGMA wal_autocheckpoint=0")
    for index in range(MINUTES, MINUTES + 1440):
        db.execute(INSERT, row(index, False))
    written = os.path.getsize(path + "-wal")
    _, frames, _ = db.execute("PRAGMA wal_checkpoint(PASSIVE)").fetchone()
    db.close()
    return written, frames


def timed(db, label, sql, arguments=()):
    best, count = None, 0
    for _ in range(15):
        started = time.perf_counter()
        count = len(db.execute(sql, arguments).fetchall())
        elapsed = time.perf_counter() - started
        best = elapsed if best is None else min(best, elapsed)
    print(f"query\t{label}\t{count} points\t{best * 1000:.2f} ms (best of 15)")


def system_history(folder):
    path = os.path.join(folder, "history-int.sqlite")
    size, _, _ = build(path, SCHEMA, real=False, row_by_row=False)
    print(f"size\tscaled integers\t{size} bytes\t{size / MINUTES:.1f} bytes a row")
    real_size, _, _ = build(os.path.join(folder, "history-real.sqlite"), real_schema(),
                            real=True, row_by_row=False)
    print(f"size\tpercent and temperature columns as REAL\t{real_size} bytes")

    live = os.path.join(folder, "history-live.sqlite")
    for label, pragmas in (
        ("default checkpoint interval", ()),
        ("journal_size_limit of 1 MiB alone", ("PRAGMA journal_size_limit=1048576",)),
        ("wal_autocheckpoint of 250 pages", ("PRAGMA wal_autocheckpoint=250",)),
        ("wal_autocheckpoint of 100 pages", ("PRAGMA wal_autocheckpoint=100",)),
        ("wal_autocheckpoint of 250 pages, synchronous FULL",
         ("PRAGMA wal_autocheckpoint=250", "PRAGMA synchronous=FULL")),
    ):
        _, peak_log, elapsed = build(live, SCHEMA, real=False, row_by_row=True, pragmas=pragmas)
        print(f"log\t{label}\tpeak {peak_log} bytes\t"
              f"{elapsed / MINUTES * 1e6:.0f} microseconds an insert")

    written, frames = log_bytes_per_day(live)
    print(f"log\tone day of one-row commits, no checkpoint\t{written} bytes\t"
          f"{written / 1440:.0f} bytes a commit, {frames} log frames")

    db = sqlite3.connect(path)
    timed(db, "24 hours, 1-minute rows", "SELECT * FROM minute WHERE ts >= ? ORDER BY ts",
          (NOW - 86400,))
    timed(db, "7 days, 15-minute buckets", BUCKETS.format(b=900), (NOW - 7 * 86400,))
    timed(db, "30 days, 1-hour buckets", BUCKETS.format(b=3600), (NOW - 30 * 86400,))
    started = time.perf_counter()
    db.execute("DELETE FROM minute WHERE ts < ?", (NOW - 29 * 86400,))
    db.commit()
    print(f"prune\tone day, 1,440 rows\t{(time.perf_counter() - started) * 1000:.2f} ms\t"
          f"file stays {os.path.getsize(path)} bytes")
    db.close()


def per_app_history(folder):
    path = os.path.join(folder, "history-apps.sqlite")
    remove(path)
    random.seed(7)
    db = sqlite3.connect(path, isolation_level=None)
    db.execute("PRAGMA journal_mode=WAL")
    db.executescript("""
    CREATE TABLE app (id INTEGER PRIMARY KEY, key TEXT UNIQUE NOT NULL, name TEXT NOT NULL);
    CREATE TABLE app_minute (ts INTEGER NOT NULL, app INTEGER NOT NULL, cpu_avg INTEGER,
      cpu_peak INTEGER, mem_avg INTEGER, mem_peak INTEGER, PRIMARY KEY (ts, app)) WITHOUT ROWID;
    """)
    db.executemany("INSERT INTO app VALUES (?,?,?)",
                   [(index, f"com.example.app{index}", f"App {index}") for index in range(1, 61)])

    def rows():
        for index in range(MINUTES):
            ts = NOW - (MINUTES - index) * 60
            for app in random.sample(range(1, 61), APPS_PER_MINUTE):
                yield (ts, app, random.randint(0, 3000), random.randint(0, 9000),
                       random.randint(50_000, 6_000_000), random.randint(50_000, 6_000_000))

    db.execute("BEGIN")
    db.executemany("INSERT INTO app_minute VALUES (?,?,?,?,?,?)", rows())
    db.execute("COMMIT")
    db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    count = db.execute("SELECT COUNT(*) FROM app_minute").fetchone()[0]
    size = os.path.getsize(path)
    print(f"size\tper-app, {APPS_PER_MINUTE} apps a minute\t{count} rows\t{size} bytes")
    started = time.perf_counter()
    points = len(db.execute("SELECT ts/3600*3600 b, app, SUM(cpu_avg)/COUNT(*), MAX(mem_peak) "
                            "FROM app_minute GROUP BY b, app").fetchall())
    print(f"query\tper-app, 30 days, 1-hour buckets\t{points} points\t"
          f"{(time.perf_counter() - started) * 1000:.0f} ms (one run)")
    db.close()


def main():
    print(f"sqlite\t{sqlite3.sqlite_version}\tpython {sys.version.split()[0]}")
    if len(sys.argv) > 1:
        os.makedirs(sys.argv[1], exist_ok=True)
        system_history(sys.argv[1])
        per_app_history(sys.argv[1])
    else:
        with tempfile.TemporaryDirectory() as folder:
            system_history(folder)
            per_app_history(folder)


if __name__ == "__main__":
    main()
