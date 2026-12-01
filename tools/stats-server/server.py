#!/usr/bin/env python3
"""mVoice anonymous usage statistics: receiver, download counter and Max's dashboard.

The app POSTs JSON to /mvoice/stats/collect about once every few hours:

  {"v": 1, "install_id": "<random UUID>", "app_version": "1.0.2", "build": "3",
   "os": "26.1", "chip": "arm64", "lang": "ru", "install_date": "2026-12-01",
   "settings": {"insertion_mode": "reliable_paste", ...},
   "days": [{"date": "2026-12-01", "counters": {"dictations": 12, ...}}],
   "events": [{"id": "<uuid>", "date": "2026-12-01", "name": "onboarding_completed",
               "props": {"origin": "first_run"}}]}

Every field is checked against a fixed list: counter and setting names come from an
allowlist, values are small integers or short lowercase tokens. Anything else is dropped,
so free text cannot be stored even if a client sent it. The IP address is never read or
written (nginx does not log this location and passes no client address).

A day's counters are cumulative: the app resends today's running totals, and the server
keeps the latest copy for (install_id, date).

Downloads: `collect-downloads` (daily systemd timer) stores GitHub release download counts
(the site's «Скачать» button points there) and counts DMG downloads by Sparkle updates from
the nginx access logs (only the number per file and day).

Dashboard: GET /mvoice/stats/ and /mvoice/stats/api/summary, behind nginx basic auth.

Standard library only. Runs on 127.0.0.1.

CLI:
  python3 server.py                     — serve
  python3 server.py collect-downloads   — GitHub + nginx logs → database
  python3 server.py summary             — the dashboard JSON on stdout
"""

from __future__ import annotations

import datetime as dt
import gzip
import json
import os
import re
import sqlite3
import sys
import threading
import time
import urllib.request
from collections import Counter, defaultdict
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HOST = os.environ.get("STATS_HOST", "127.0.0.1")
PORT = int(os.environ.get("STATS_PORT", "8788"))
DATA_DIR = Path(os.environ.get("STATS_DATA_DIR", "/var/lib/mvoice-stats"))
DB_PATH = DATA_DIR / "stats.db"
MAX_BODY = int(os.environ.get("STATS_MAX_BODY", str(64 * 1024)))
MAX_DB_BYTES = int(os.environ.get("STATS_MAX_DB", str(512 * 1024 * 1024)))
# Global cap on accepted requests per minute (no per-IP limits: the IP is not read).
MAX_PER_MINUTE = int(os.environ.get("STATS_MAX_PER_MINUTE", "600"))
GITHUB_REPO = os.environ.get("STATS_GITHUB_REPO", "kegfire-ship-it/mvoice-macos")
NGINX_LOG_DIR = Path(os.environ.get("STATS_NGINX_LOG_DIR", "/var/log/nginx"))
PANEL_FILE = Path(__file__).with_name("panel.html")
# Local testing only: keep every raw body as received, to check what the app really sends.
DUMP_DIR = os.environ.get("STATS_DUMP_DIR")

# ---------------------------------------------------------------- allowlists

UUID_RE = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
TOKEN_RE = re.compile(r"^[a-z0-9][a-z0-9_.\-]{0,39}$")
VERSION_RE = re.compile(r"^[0-9][0-9A-Za-z.\-]{0,23}$")
OS_RE = re.compile(r"^\d{1,2}(\.\d{1,2}){0,2}$")
LANG_RE = re.compile(r"^[a-z]{2,3}([_-][A-Za-z]{2,4})?$")

# Exact counter names.
COUNTERS = {
    "app_active", "app_launches",
    "dictations", "dictation_audio_ms", "dictation_words", "dictations_empty",
    "dictations_cancelled", "dictations_failed",
    "dict_replacements", "dict_suggest_shown",
    "history_copy", "paste_last", "spoken_send",
    "feedback_sent", "screenshots",
}
# Counter families: prefix + token suffix (model names, outcomes, screens...).
COUNTER_PREFIXES = (
    "model.", "insert.", "insert_path.", "screen.", "settings_tab.", "dict_suggest.", "trigger.",
)
SETTINGS = {
    "hotkey_mode", "insertion_mode", "speech_model", "save_history", "save_audio",
    "remove_fillers", "spoken_punctuation", "literal_formatting", "lowercase_mode",
    "continuous_dictation", "smart_capitalization", "duck_output", "pause_media",
    "sounds", "launch_at_login", "show_in_dock", "theme", "mic_selection",
    "dictionary_words", "auto_dictionary", "pronunciation_matching", "vocabulary_boost",
    "spoken_send", "paste_last_shortcut", "cancel_shortcut", "copy_to_clipboard",
    "return_to_field", "skip_silent", "app_language", "dictation_language",
    "show_paste_alerts", "undelivered_card", "shortcut_count", "accent",
}
EVENTS = {
    "first_open", "onboarding_started", "onboarding_step_viewed", "onboarding_step_completed",
    "onboarding_completed", "onboarding_tryout_finished", "onboarding_tryout_attempt",
    "model_download_finished", "stats_enabled",
}
EVENT_PROPS = {
    "origin", "step", "outcome", "method", "stage", "model", "provider", "source",
    "duration_s", "attempts", "completes_flow",
}

MAX_COUNTER_VALUE = 1_000_000_000


def clean_token(value: object) -> str | None:
    if isinstance(value, bool):
        return "1" if value else "0"
    if isinstance(value, int):
        return str(value) if 0 <= value <= 1_000_000 else None
    if isinstance(value, str) and TOKEN_RE.match(value):
        return value
    return None


def valid_date(value: object, today: dt.date) -> bool:
    if not isinstance(value, str) or not DATE_RE.match(value):
        return False
    try:
        day = dt.date.fromisoformat(value)
    except ValueError:
        return False
    return today - dt.timedelta(days=400) <= day <= today + dt.timedelta(days=1)


def counter_allowed(name: str) -> bool:
    if name in COUNTERS:
        return True
    for prefix in COUNTER_PREFIXES:
        if name.startswith(prefix) and TOKEN_RE.match(name[len(prefix):]):
            return True
    return False


def sanitize(payload: object, today: dt.date | None = None) -> dict | None:
    """Returns only the allowed part of a payload, or None if it has no valid install id."""
    today = today or dt.date.today()
    if not isinstance(payload, dict):
        return None
    install_id = payload.get("install_id")
    if not isinstance(install_id, str) or not UUID_RE.match(install_id):
        return None

    def meta(key: str, pattern: re.Pattern[str]) -> str | None:
        value = payload.get(key)
        return value if isinstance(value, str) and pattern.match(value) else None

    install_date = payload.get("install_date")
    out: dict = {
        "install_id": install_id.lower(),
        "app_version": meta("app_version", VERSION_RE),
        "build": meta("build", VERSION_RE),
        "os": meta("os", OS_RE),
        "chip": payload.get("chip") if payload.get("chip") in ("arm64", "x86_64") else None,
        "lang": meta("lang", LANG_RE),
        "install_date": install_date if valid_date(install_date, today) else None,
        "settings": {},
        "days": [],
        "events": [],
    }
    settings = payload.get("settings")
    if isinstance(settings, dict):
        for key, value in list(settings.items())[:100]:
            token = clean_token(value)
            if key in SETTINGS and token is not None:
                out["settings"][key] = token

    days = payload.get("days")
    if isinstance(days, list):
        for day in days[:60]:
            if not isinstance(day, dict) or not valid_date(day.get("date"), today):
                continue
            counters = {}
            raw = day.get("counters")
            if isinstance(raw, dict):
                for key, value in list(raw.items())[:300]:
                    if (
                        isinstance(key, str) and counter_allowed(key)
                        and isinstance(value, int) and not isinstance(value, bool)
                        and 0 <= value <= MAX_COUNTER_VALUE
                    ):
                        counters[key] = value
            out["days"].append({"date": day["date"], "counters": counters})

    events = payload.get("events")
    if isinstance(events, list):
        for event in events[:300]:
            if not isinstance(event, dict):
                continue
            event_id, name = event.get("id"), event.get("name")
            if not (isinstance(event_id, str) and UUID_RE.match(event_id)):
                continue
            if name not in EVENTS or not valid_date(event.get("date"), today):
                continue
            props = {}
            raw = event.get("props")
            if isinstance(raw, dict):
                for key, value in list(raw.items())[:20]:
                    token = clean_token(value)
                    if key in EVENT_PROPS and token is not None:
                        props[key] = token
            out["events"].append({"id": event_id.lower(), "date": event["date"], "name": name, "props": props})
    return out


# ---------------------------------------------------------------- storage

SCHEMA = """
CREATE TABLE IF NOT EXISTS installs (
    install_id TEXT PRIMARY KEY,
    first_seen TEXT NOT NULL,
    last_seen TEXT NOT NULL,
    install_date TEXT,
    app_version TEXT, build TEXT, os TEXT, chip TEXT, lang TEXT,
    settings TEXT NOT NULL DEFAULT '{}'
);
CREATE TABLE IF NOT EXISTS days (
    install_id TEXT NOT NULL,
    date TEXT NOT NULL,
    app_version TEXT,
    counters TEXT NOT NULL,
    PRIMARY KEY (install_id, date)
);
CREATE INDEX IF NOT EXISTS days_date ON days(date);
CREATE TABLE IF NOT EXISTS events (
    id TEXT PRIMARY KEY,
    install_id TEXT NOT NULL,
    date TEXT NOT NULL,
    name TEXT NOT NULL,
    props TEXT NOT NULL,
    app_version TEXT
);
CREATE INDEX IF NOT EXISTS events_name ON events(name);
CREATE TABLE IF NOT EXISTS github_downloads (
    date TEXT NOT NULL,
    tag TEXT NOT NULL,
    asset TEXT NOT NULL,
    total INTEGER NOT NULL,
    PRIMARY KEY (date, tag, asset)
);
CREATE TABLE IF NOT EXISTS update_downloads (
    date TEXT NOT NULL,
    file TEXT NOT NULL,
    count INTEGER NOT NULL,
    PRIMARY KEY (date, file)
);
"""

_write_lock = threading.Lock()


def connect() -> sqlite3.Connection:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(DB_PATH, timeout=10)
    conn.execute("PRAGMA journal_mode=WAL")
    conn.executescript(SCHEMA)
    return conn


def store(clean: dict, now: dt.datetime | None = None) -> None:
    now = now or dt.datetime.now(dt.timezone.utc)
    today = now.date().isoformat()
    install_id = clean["install_id"]
    with _write_lock, connect() as conn:
        conn.execute(
            """INSERT INTO installs (install_id, first_seen, last_seen, install_date, app_version, build, os, chip, lang, settings)
               VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
               ON CONFLICT(install_id) DO UPDATE SET
                 last_seen = excluded.last_seen,
                 install_date = COALESCE(installs.install_date, excluded.install_date),
                 app_version = COALESCE(excluded.app_version, installs.app_version),
                 build = COALESCE(excluded.build, installs.build),
                 os = COALESCE(excluded.os, installs.os),
                 chip = COALESCE(excluded.chip, installs.chip),
                 lang = COALESCE(excluded.lang, installs.lang),
                 settings = CASE WHEN excluded.settings = '{}' THEN installs.settings ELSE excluded.settings END""",
            (
                install_id, today, today, clean["install_date"], clean["app_version"], clean["build"],
                clean["os"], clean["chip"], clean["lang"], json.dumps(clean["settings"], sort_keys=True),
            ),
        )
        for day in clean["days"]:
            conn.execute(
                """INSERT INTO days (install_id, date, app_version, counters) VALUES (?, ?, ?, ?)
                   ON CONFLICT(install_id, date) DO UPDATE SET
                     counters = excluded.counters, app_version = excluded.app_version""",
                (install_id, day["date"], clean["app_version"], json.dumps(day["counters"], sort_keys=True)),
            )
        for event in clean["events"]:
            conn.execute(
                "INSERT OR IGNORE INTO events (id, install_id, date, name, props, app_version) VALUES (?, ?, ?, ?, ?, ?)",
                (event["id"], install_id, event["date"], event["name"], json.dumps(event["props"], sort_keys=True),
                 clean["app_version"]),
            )


def db_too_big() -> bool:
    total = 0
    for suffix in ("", "-wal"):
        path = Path(str(DB_PATH) + suffix)
        if path.exists():
            total += path.stat().st_size
    return total > MAX_DB_BYTES


# ---------------------------------------------------------------- downloads

def collect_github(conn: sqlite3.Connection, today: str) -> int:
    url = f"https://api.github.com/repos/{GITHUB_REPO}/releases?per_page=100"
    request = urllib.request.Request(url, headers={"Accept": "application/vnd.github+json", "User-Agent": "mvoice-stats"})
    with urllib.request.urlopen(request, timeout=30) as response:
        releases = json.load(response)
    rows = 0
    for release in releases:
        for asset in release.get("assets", []):
            if not str(asset.get("name", "")).endswith(".dmg"):
                continue
            conn.execute(
                "INSERT OR REPLACE INTO github_downloads (date, tag, asset, total) VALUES (?, ?, ?, ?)",
                (today, release.get("tag_name", "?"), asset["name"], int(asset.get("download_count", 0))),
            )
            rows += 1
    return rows


LOG_LINE_RE = re.compile(
    r'\[(\d{2})/(\w{3})/(\d{4}):[^\]]+\] "GET /mvoice/downloads/(mVoice-[0-9A-Za-z.\-]+\.dmg) HTTP/[^"]*" (\d{3}) \S+ "[^"]*" "([^"]*)"'
)
MONTHS = {m: i for i, m in enumerate(["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"], 1)}
BOT_RE = re.compile(r"bot|crawl|spider|curl|wget|python|preview", re.IGNORECASE)


def count_update_downloads(log_dir: Path) -> dict[tuple[str, str], int]:
    """GET 200 of an update DMG per (date, file), from every access log nginx still keeps."""
    counts: Counter = Counter()
    for path in sorted(log_dir.glob("access.log*")):
        opener = gzip.open if path.suffix == ".gz" else open
        try:
            with opener(path, "rt", errors="replace") as handle:
                for line in handle:
                    if "/mvoice/downloads/" not in line:
                        continue
                    match = LOG_LINE_RE.search(line)
                    if not match or match.group(5) != "200" or BOT_RE.search(match.group(6)):
                        continue
                    day, month, year = match.group(1), MONTHS.get(match.group(2), 0), match.group(3)
                    counts[(f"{year}-{month:02d}-{day}", match.group(4))] += 1
        except OSError:
            continue
    return dict(counts)


def collect_downloads() -> None:
    today = dt.date.today().isoformat()
    with _write_lock, connect() as conn:
        try:
            print("github assets:", collect_github(conn, today))
        except Exception as error:  # noqa: BLE001 - the nginx part still runs
            print("github failed:", error, file=sys.stderr)
        counts = count_update_downloads(NGINX_LOG_DIR)
        for (date, file), count in counts.items():
            # A day only grows: the oldest log may be partly rotated away.
            conn.execute(
                """INSERT INTO update_downloads (date, file, count) VALUES (?, ?, ?)
                   ON CONFLICT(date, file) DO UPDATE SET count = MAX(update_downloads.count, excluded.count)""",
                (date, file, count),
            )
        print("update download days:", len(counts))


# ---------------------------------------------------------------- summary

def is_active(counters: dict) -> bool:
    return counters.get("app_active", 0) > 0 or counters.get("dictations", 0) > 0


def summary(today: dt.date | None = None) -> dict:
    today = today or dt.date.today()
    conn = connect()
    days = [
        (install_id, dt.date.fromisoformat(date), version, json.loads(counters))
        for install_id, date, version, counters in conn.execute("SELECT install_id, date, app_version, counters FROM days")
    ]
    installs = {
        row[0]: {"install_date": row[1], "app_version": row[2], "os": row[3], "chip": row[4], "lang": row[5],
                 "settings": json.loads(row[6]), "first_seen": row[7], "last_seen": row[8]}
        for row in conn.execute(
            "SELECT install_id, install_date, app_version, os, chip, lang, settings, first_seen, last_seen FROM installs"
        )
    }
    events = [
        (install_id, date, name, json.loads(props))
        for install_id, date, name, props in conn.execute("SELECT install_id, date, name, props FROM events")
    ]

    active_by_install: dict[str, set[dt.date]] = defaultdict(set)
    for install_id, day, _, counters in days:
        if is_active(counters):
            active_by_install[install_id].add(day)

    def active_between(start: dt.date, end: dt.date) -> set[str]:
        return {i for i, ds in active_by_install.items() if any(start <= d <= end for d in ds)}

    # Daily series for the last 60 days.
    horizon = 60
    series = []
    totals_by_day: dict[dt.date, Counter] = defaultdict(Counter)
    for install_id, day, _, counters in days:
        totals_by_day[day].update(counters)
    first_day: dict[str, dt.date] = {}
    for install_id, info in installs.items():
        candidates = [dt.date.fromisoformat(info["first_seen"])]
        if info["install_date"]:
            candidates.append(dt.date.fromisoformat(info["install_date"]))
        if active_by_install.get(install_id):
            candidates.append(min(active_by_install[install_id]))
        first_day[install_id] = min(candidates)
    for offset in range(horizon - 1, -1, -1):
        day = today - dt.timedelta(days=offset)
        totals = totals_by_day.get(day, Counter())
        series.append({
            "date": day.isoformat(),
            "dau": len(active_between(day, day)),
            "wau": len(active_between(day - dt.timedelta(days=6), day)),
            "new": sum(1 for d in first_day.values() if d == day),
            "dictations": totals.get("dictations", 0),
            "audio_hours": round(totals.get("dictation_audio_ms", 0) / 3_600_000, 2),
            "words": totals.get("dictation_words", 0),
        })

    # Retention: of installs at least 14 days old, who was active on days 7–13.
    cohorts = []
    eligible = [i for i, d in first_day.items() if (today - d).days >= 13]
    retained = [
        i for i in eligible
        if any(7 <= (d - first_day[i]).days <= 13 for d in active_by_install.get(i, ()))
    ]
    day1_eligible = [i for i, d in first_day.items() if (today - d).days >= 1]
    day1 = [i for i in day1_eligible if any((d - first_day[i]).days >= 1 for d in active_by_install.get(i, ()))]
    by_week: dict[str, list[str]] = defaultdict(list)
    for install_id, day in first_day.items():
        monday = day - dt.timedelta(days=day.weekday())
        by_week[monday.isoformat()].append(install_id)
    for week in sorted(by_week)[-12:]:
        members = by_week[week]
        start = dt.date.fromisoformat(week)
        row = {"week": week, "installs": len(members), "weeks": []}
        for n in range(0, 8):
            if start + dt.timedelta(days=7 * n) > today:
                break
            alive = sum(
                1 for i in members
                if any(7 * n <= (d - first_day[i]).days <= 7 * n + 6 for d in active_by_install.get(i, ()))
            )
            row["weeks"].append(alive)
        cohorts.append(row)

    # Usage and features over the last 30 days.
    window_start = today - dt.timedelta(days=29)
    recent = [(i, d, c) for i, d, _, c in days if d >= window_start]
    active30 = active_between(window_start, today)
    per_install: dict[str, Counter] = defaultdict(Counter)
    for install_id, _, counters in recent:
        per_install[install_id].update(counters)
    totals30: Counter = Counter()
    for counters in per_install.values():
        totals30.update(counters)
    users_with: Counter = Counter()
    for counters in per_install.values():
        for key, value in counters.items():
            if value > 0:
                users_with[key] += 1

    def median(values: list[float]) -> float:
        values = sorted(values)
        if not values:
            return 0
        mid = len(values) // 2
        return values[mid] if len(values) % 2 else (values[mid - 1] + values[mid]) / 2

    dictating = [c for c in per_install.values() if c.get("dictations", 0) > 0]
    usage = {
        "dictations": totals30.get("dictations", 0),
        "audio_hours": round(totals30.get("dictation_audio_ms", 0) / 3_600_000, 2),
        "words": totals30.get("dictation_words", 0),
        "dictating_users": len(dictating),
        "median_dictations_per_user": median([c["dictations"] for c in dictating]),
        "median_minutes_per_user": round(median([c.get("dictation_audio_ms", 0) / 60_000 for c in dictating]), 1),
        "median_seconds_per_dictation": round(
            totals30.get("dictation_audio_ms", 0) / 1000 / totals30["dictations"], 1
        ) if totals30.get("dictations") else 0,
        "empty": totals30.get("dictations_empty", 0),
        "cancelled": totals30.get("dictations_cancelled", 0),
    }

    def family(prefix: str) -> list[dict]:
        rows = [
            {"name": key[len(prefix):], "count": value, "users": users_with.get(key, 0)}
            for key, value in totals30.items() if key.startswith(prefix)
        ]
        return sorted(rows, key=lambda r: -r["count"])

    features = [
        {"key": key, "count": totals30.get(key, 0), "users": users_with.get(key, 0)}
        for key in ("dict_replacements", "dict_suggest_shown", "dict_suggest.accepted", "history_copy",
                    "paste_last", "spoken_send", "screenshots", "feedback_sent",
                    "screen.history", "screen.dictionary", "screen.model",
                    "settings_tab.general", "settings_tab.dictation", "settings_tab.shortcuts",
                    "settings_tab.snapshots")
    ]

    # Settings: the latest snapshot of every install active in the last 30 days.
    settings_dist: dict[str, Counter] = defaultdict(Counter)
    for install_id in active30:
        for key, value in installs.get(install_id, {}).get("settings", {}).items():
            settings_dist[key][value] += 1
    versions = Counter(installs[i]["app_version"] or "?" for i in active30 if i in installs)
    os_versions = Counter((installs[i]["os"] or "?").split(".")[0] for i in active30 if i in installs)
    langs = Counter(installs[i]["lang"] or "?" for i in active30 if i in installs)
    chips = Counter(installs[i]["chip"] or "?" for i in active30 if i in installs)

    # Onboarding funnel: distinct installs per step.
    funnel_sets: dict[str, set[str]] = defaultdict(set)
    downloads_outcome: Counter = Counter()
    download_durations: list[float] = []
    for install_id, _, name, props in events:
        if name == "onboarding_started":
            funnel_sets["started"].add(install_id)
        elif name == "onboarding_step_viewed":
            funnel_sets["viewed." + props.get("step", "?")].add(install_id)
        elif name == "onboarding_completed":
            funnel_sets["completed"].add(install_id)
        elif name == "onboarding_tryout_finished":
            funnel_sets["tryout." + props.get("outcome", "?")].add(install_id)
        elif name == "model_download_finished":
            downloads_outcome[f'{props.get("model", "?")}:{props.get("outcome", "?")}'] += 1
            if props.get("outcome") == "succeeded" and props.get("duration_s", "").isdigit():
                download_durations.append(int(props["duration_s"]))
    funnel = {key: len(value) for key, value in funnel_sets.items()}

    # Downloads.
    gh_rows = conn.execute("SELECT date, tag, asset, total FROM github_downloads ORDER BY date").fetchall()
    latest_date = gh_rows[-1][0] if gh_rows else None
    gh_by_version = [
        {"tag": tag, "total": total} for date, tag, asset, total in gh_rows if date == latest_date
    ]
    gh_daily: dict[str, int] = {}
    totals_by_date: dict[str, int] = defaultdict(int)
    for date, _, _, total in gh_rows:
        totals_by_date[date] += total
    previous = None
    for date in sorted(totals_by_date):
        if previous is not None:
            gh_daily[date] = max(totals_by_date[date] - previous, 0)
        previous = totals_by_date[date]
    upd_rows = conn.execute("SELECT date, file, count FROM update_downloads ORDER BY date").fetchall()
    update_daily: dict[str, int] = defaultdict(int)
    update_by_file: Counter = Counter()
    for date, file, count in upd_rows:
        update_daily[date] += count
        update_by_file[file] += count

    conn.close()
    return {
        "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
        "today": today.isoformat(),
        "users": {
            "dau": len(active_between(today, today)),
            "wau": len(active_between(today - dt.timedelta(days=6), today)),
            "mau": len(active30),
            "installs_total": len(installs),
            "week2_retention": {"eligible": len(eligible), "retained": len(retained)},
            "day1_retention": {"eligible": len(day1_eligible), "retained": len(day1)},
        },
        "series": series,
        "cohorts": cohorts,
        "usage": usage,
        "features": features,
        "models": family("model."),
        "triggers": family("trigger."),
        "insert_outcomes": family("insert."),
        "insert_paths": family("insert_path."),
        "dict_suggest": family("dict_suggest."),
        "settings": {k: dict(v.most_common()) for k, v in sorted(settings_dist.items())},
        "versions": dict(versions.most_common()),
        "os": dict(os_versions.most_common()),
        "langs": dict(langs.most_common()),
        "chips": dict(chips.most_common()),
        "funnel": funnel,
        "model_downloads": dict(downloads_outcome.most_common()),
        "model_download_median_s": median(download_durations),
        "downloads": {
            "github_total": sum(r["total"] for r in gh_by_version),
            "github_by_version": gh_by_version,
            "github_daily": gh_daily,
            "github_checked": latest_date,
            "updates_total": sum(update_by_file.values()),
            "updates_daily": dict(update_daily),
            "updates_by_file": dict(update_by_file.most_common()),
        },
    }


# ---------------------------------------------------------------- HTTP

_rate_lock = threading.Lock()
_rate_window = [0.0, 0]


def rate_ok() -> bool:
    with _rate_lock:
        now = time.monotonic()
        if now - _rate_window[0] > 60:
            _rate_window[0], _rate_window[1] = now, 0
        _rate_window[1] += 1
        return _rate_window[1] <= MAX_PER_MINUTE


class Handler(BaseHTTPRequestHandler):
    server_version = "mvoice-stats"
    sys_version = ""

    def _send(self, status: int, body: bytes = b"", content_type: str = "application/json") -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        if body:
            self.wfile.write(body)

    def do_POST(self) -> None:  # noqa: N802
        if self.path.split("?")[0] != "/mvoice/stats/collect":
            return self._send(404)
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            return self._send(400)
        if length <= 0 or length > MAX_BODY:
            return self._send(413)
        if not rate_ok():
            return self._send(429)
        if db_too_big():
            return self._send(507)
        try:
            payload = json.loads(self.rfile.read(length))
        except (ValueError, UnicodeDecodeError):
            return self._send(400)
        if DUMP_DIR:
            Path(DUMP_DIR).mkdir(parents=True, exist_ok=True)
            (Path(DUMP_DIR) / f"{time.time():.3f}.json").write_text(json.dumps(payload, ensure_ascii=False, indent=2))
        clean = sanitize(payload)
        if clean is None:
            return self._send(422)
        try:
            store(clean)
        except sqlite3.Error:
            return self._send(503)
        self._send(200, b'{"ok":true}')

    def do_GET(self) -> None:  # noqa: N802
        path = self.path.split("?")[0]
        if path == "/mvoice/stats":
            self.send_response(301)
            self.send_header("Location", "/mvoice/stats/")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return None
        if path == "/mvoice/stats/":
            try:
                return self._send(200, PANEL_FILE.read_bytes(), "text/html; charset=utf-8")
            except OSError:
                return self._send(500)
        if path == "/mvoice/stats/api/summary":
            return self._send(200, json.dumps(summary(), ensure_ascii=False).encode())
        self._send(404)

    def log_message(self, *_: object) -> None:
        # Nothing about the request (and never the client address) is logged.
        return


def main() -> None:
    command = sys.argv[1] if len(sys.argv) > 1 else "serve"
    if command == "collect-downloads":
        collect_downloads()
    elif command == "summary":
        print(json.dumps(summary(), ensure_ascii=False, indent=2))
    elif command == "serve":
        connect().close()
        ThreadingHTTPServer((HOST, PORT), Handler).serve_forever()
    else:
        sys.exit(f"unknown command: {command}")


if __name__ == "__main__":
    main()
