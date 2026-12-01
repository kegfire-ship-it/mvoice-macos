"""Tests for the stats receiver: sanitizing, storage, summary, HTTP, log parsing.

python3 -m unittest -v test_server.py
"""

from __future__ import annotations

import datetime as dt
import gzip
import json
import os
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
import uuid
from http.server import ThreadingHTTPServer
from pathlib import Path

TMP = tempfile.mkdtemp()
os.environ["STATS_DATA_DIR"] = TMP
import server  # noqa: E402

TODAY = dt.date(2026, 12, 1)


def payload(**overrides):
    body = {
        "v": 1,
        "install_id": str(uuid.uuid4()),
        "app_version": "1.0.2",
        "build": "3",
        "os": "26.1",
        "chip": "arm64",
        "lang": "ru",
        "install_date": "2026-11-20",
        "settings": {"insertion_mode": "reliable_paste", "save_history": True},
        "days": [{"date": "2026-12-01", "counters": {"app_active": 1, "dictations": 3, "dictation_audio_ms": 60000,
                                                    "model.parakeet_tdt": 3, "insert.dispatched": 3}}],
        "events": [{"id": str(uuid.uuid4()), "date": "2026-12-01", "name": "onboarding_started",
                    "props": {"origin": "first_run"}}],
    }
    body.update(overrides)
    return body


class SanitizeTests(unittest.TestCase):
    def test_keeps_allowed_fields(self):
        clean = server.sanitize(payload(), TODAY)
        self.assertEqual(clean["settings"], {"insertion_mode": "reliable_paste", "save_history": "1"})
        self.assertEqual(clean["days"][0]["counters"]["dictations"], 3)
        self.assertEqual(clean["events"][0]["props"], {"origin": "first_run"})

    def test_drops_free_text_everywhere(self):
        text = "Привет, это секретный текст диктовки"
        body = payload(
            settings={"insertion_mode": text, "window_title": "Mail", "theme": "dark"},
            days=[{"date": "2026-12-01", "counters": {
                "dictations": 1, "text": 5, "model.Hello World": 1, "insert.dispatched": "3",
                "app_name.safari": 1, "dictation_words": -1,
            }}],
            events=[
                {"id": str(uuid.uuid4()), "date": "2026-12-01", "name": "onboarding_started",
                 "props": {"origin": text, "path": "/Users/max", "step": "welcome"}},
                {"id": str(uuid.uuid4()), "date": "2026-12-01", "name": "custom_text", "props": {}},
            ],
            email="max@example.com",
        )
        clean = server.sanitize(body, TODAY)
        self.assertEqual(clean["settings"], {"theme": "dark"})
        self.assertEqual(clean["days"][0]["counters"], {"dictations": 1})
        self.assertEqual(len(clean["events"]), 1)
        self.assertEqual(clean["events"][0]["props"], {"step": "welcome"})
        self.assertNotIn("email", clean)
        self.assertNotIn(text, json.dumps(clean, ensure_ascii=False))

    def test_rejects_bad_install_id_and_dates(self):
        self.assertIsNone(server.sanitize(payload(install_id="max"), TODAY))
        clean = server.sanitize(payload(days=[{"date": "2030-01-01", "counters": {"dictations": 1}}],
                                        install_date="yesterday"), TODAY)
        self.assertEqual(clean["days"], [])
        self.assertIsNone(clean["install_date"])


class StoreAndSummaryTests(unittest.TestCase):
    def setUp(self):
        for suffix in ("", "-wal", "-shm"):
            Path(str(server.DB_PATH) + suffix).unlink(missing_ok=True)

    def test_day_is_replaced_not_added(self):
        body = payload()
        server.store(server.sanitize(body, TODAY))
        body["days"][0]["counters"]["dictations"] = 5
        server.store(server.sanitize(body, TODAY))
        stats = server.summary(TODAY)
        self.assertEqual(stats["usage"]["dictations"], 5)
        self.assertEqual(stats["users"]["dau"], 1)
        self.assertEqual(stats["users"]["installs_total"], 1)

    def test_events_are_deduplicated(self):
        body = payload()
        server.store(server.sanitize(body, TODAY))
        server.store(server.sanitize(body, TODAY))
        self.assertEqual(server.summary(TODAY)["funnel"]["started"], 1)

    def test_retention_and_features(self):
        old = payload(install_date="2026-11-01", days=[
            {"date": "2026-11-01", "counters": {"app_active": 1, "dictations": 2}},
            {"date": "2026-11-10", "counters": {"app_active": 1, "dictations": 1, "history_copy": 2}},
        ])
        gone = payload(install_date="2026-11-01", days=[{"date": "2026-11-01", "counters": {"app_active": 1}}])
        for body in (old, gone):
            server.store(server.sanitize(body, TODAY))
        stats = server.summary(TODAY)
        self.assertEqual(stats["users"]["week2_retention"], {"eligible": 2, "retained": 1})
        feature = next(f for f in stats["features"] if f["key"] == "history_copy")
        self.assertEqual((feature["count"], feature["users"]), (2, 1))


class HTTPTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.httpd = ThreadingHTTPServer(("127.0.0.1", 0), server.Handler)
        cls.base = f"http://127.0.0.1:{cls.httpd.server_address[1]}"
        threading.Thread(target=cls.httpd.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()

    def post(self, body: bytes):
        request = urllib.request.Request(self.base + "/mvoice/stats/collect", data=body,
                                         headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(request) as response:
                return response.status
        except urllib.error.HTTPError as error:
            return error.code

    def test_collect(self):
        self.assertEqual(self.post(json.dumps(payload()).encode()), 200)
        self.assertEqual(self.post(b"not json"), 400)
        self.assertEqual(self.post(json.dumps({"install_id": "x"}).encode()), 422)
        self.assertEqual(self.post(b"x" * (server.MAX_BODY + 1)), 413)

    def test_panel_and_summary(self):
        with urllib.request.urlopen(self.base + "/mvoice/stats/") as response:
            self.assertIn(b"mVoice", response.read())
        with urllib.request.urlopen(self.base + "/mvoice/stats/api/summary") as response:
            self.assertIn("users", json.load(response))


class LogTests(unittest.TestCase):
    def test_counts_only_real_get_200(self):
        logs = Path(tempfile.mkdtemp())
        lines = [
            '1.2.3.4 - - [01/Dec/2026:10:00:00 +0100] "GET /mvoice/downloads/mVoice-1.0.1-2.dmg HTTP/1.1" 200 9 "-" "mVoice/2 Sparkle/2.6"',
            '1.2.3.4 - - [01/Dec/2026:10:00:01 +0100] "GET /mvoice/downloads/mVoice-1.0.1-2.dmg HTTP/1.1" 200 9 "-" "mVoice/2 Sparkle/2.6"',
            '1.2.3.4 - - [01/Dec/2026:10:00:02 +0100] "HEAD /mvoice/downloads/mVoice-1.0.1-2.dmg HTTP/1.1" 200 0 "-" "curl/8"',
            '1.2.3.4 - - [01/Dec/2026:10:00:03 +0100] "GET /mvoice/downloads/mVoice-1.0.1-2.dmg HTTP/1.1" 206 9 "-" "mVoice/2"',
            '1.2.3.4 - - [01/Dec/2026:10:00:04 +0100] "GET /mvoice/downloads/mVoice-1.0.1-2.dmg HTTP/1.1" 200 9 "-" "Googlebot"',
        ]
        (logs / "access.log").write_text("\n".join(lines[:3]) + "\n")
        with gzip.open(logs / "access.log.2.gz", "wt") as handle:
            handle.write("\n".join(lines[3:]) + "\n")
        self.assertEqual(server.count_update_downloads(logs), {("2026-12-01", "mVoice-1.0.1-2.dmg"): 2})


if __name__ == "__main__":
    unittest.main()
