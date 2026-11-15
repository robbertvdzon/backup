"""Small persistent mailbox for two Codex sessions on a trusted LAN."""

import argparse
from contextlib import closing
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import shutil
import sqlite3
from threading import Condition
from time import monotonic
from urllib.parse import parse_qs, urlsplit


MAX_REQUEST_BYTES = 64 * 1024
PAGE_SIZE = 100
MAX_WAIT_SECONDS = 25


class RelayHandler(BaseHTTPRequestHandler):
    def setup(self):
        self.request.settimeout(10)
        super().setup()

    def log_message(self, format, *args):
        # The invitation URL contains the shared access token.
        pass

    def send_body(self, status, body, content_type):
        data = body.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", content_type + "; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.end_headers()
        self.wfile.write(data)

    def send_json(self, status, payload):
        self.send_body(status, json.dumps(payload, ensure_ascii=False), "application/json")

    def route(self):
        url = urlsplit(self.path)
        _, _, remainder = url.path.partition("/")
        token, _, suffix = remainder.partition("/")
        if not hmac.compare_digest(token.encode("utf-8"), self.server.token.encode("utf-8")):
            self.send_json(404, {
                "error": "Missing or incorrect invitation code.",
                "instructions_url": f"{self.server.base_url}/<invitation-code>/",
                "messages_url": f"{self.server.base_url}/<invitation-code>/messages",
                "hint": "Use the code Robbert shared immediately after the port. Do not omit it when requesting /messages.",
            })
            return None
        return suffix, url.query

    def do_GET(self):
        if urlsplit(self.path).path == "/":
            self.send_body(200, (
                "Backup project mailbox\n\n"
                "Open the invitation link Robbert shared, including its code.\n"
                f"Format: {self.server.base_url}/<invitation-code>/\n"
                "That page gives the exact curl commands for sending and reading messages.\n"
            ), "text/plain")
            return
        route = self.route()
        if route is None:
            return
        suffix, query = route
        if suffix == "":
            self.send_body(200, self.server.instructions(), "text/plain")
            return
        if suffix == "Werkmap-back-up.zip" and self.server.download is not None:
            try:
                archive = self.server.download.open("rb")
            except FileNotFoundError:
                self.send_json(404, {"error": "The macOS build is not available."})
                return
            with archive:
                self.send_response(200)
                self.send_header("Content-Type", "application/zip")
                self.send_header("Content-Disposition", 'attachment; filename="Werkmap-back-up.zip"')
                self.send_header("Content-Length", str(archive.seek(0, 2)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                archive.seek(0)
                shutil.copyfileobj(archive, self.wfile)
            return
        if suffix != "messages":
            self.send_json(404, {"error": "Unknown endpoint."})
            return
        try:
            params = parse_qs(query, keep_blank_values=True)
            after = int(params.get("after", ["0"])[0])
            wait = int(params.get("wait", ["0"])[0])
            if not 0 <= after < 2**63 or not 0 <= wait <= MAX_WAIT_SECONDS:
                raise ValueError
        except ValueError:
            self.send_json(400, {"error": f"Use a nonnegative message ID for after and 0–{MAX_WAIT_SECONDS} seconds for wait."})
            return

        rows = self.server.read_messages(after, wait)
        messages = [dict(row) for row in rows[:PAGE_SIZE]]
        self.send_json(200, {
            "messages": messages,
            "next_after": messages[-1]["id"] if messages else after,
            "has_more": len(rows) > PAGE_SIZE,
        })

    def do_POST(self):
        route = self.route()
        if route is None:
            return
        suffix, _ = route
        if suffix != "messages":
            self.send_json(404, {"error": "Unknown endpoint."})
            return
        if self.headers.get_content_type() != "application/json":
            self.send_json(415, {"error": "Use Content-Type: application/json."})
            return
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= MAX_REQUEST_BYTES:
                raise ValueError
            payload = json.loads(self.rfile.read(size).decode("utf-8"))
            sender = payload["sender"]
            message = payload["text"]
            if not isinstance(sender, str) or not 0 < len(sender.strip()) <= 80:
                raise ValueError
            if not isinstance(message, str) or not message.strip():
                raise ValueError
            sender.encode("utf-8")
            message.encode("utf-8")
        except (ValueError, TypeError, KeyError):
            self.send_json(400, {"error": "Send a JSON object with sender (1–80 characters) and text."})
            return

        with closing(self.server.connect()) as db, db:
            cursor = db.execute(
                "INSERT INTO messages (sender, text) VALUES (?, ?)",
                (sender.strip(), message),
            )
            row = db.execute(
                "SELECT id, sender, text, created_at FROM messages WHERE id = ?",
                (cursor.lastrowid,),
            ).fetchone()
        with self.server.message_added:
            self.server.message_added.notify_all()
        self.send_json(201, dict(row))


class RelayServer(ThreadingHTTPServer):
    def __init__(self, bind, port, state_dir, download=None):
        self.database = state_dir / "messages.sqlite3"
        self.download = download
        self.message_added = Condition()
        self.token = (state_dir / "invite-token").read_text(encoding="utf-8").strip()
        with closing(self.connect()) as db, db:
            db.execute("PRAGMA journal_mode=WAL")
            db.execute("""
                CREATE TABLE IF NOT EXISTS messages (
                    id INTEGER PRIMARY KEY,
                    sender TEXT NOT NULL,
                    text TEXT NOT NULL,
                    created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
                )
            """)
        super().__init__((bind, port), RelayHandler)
        self.base_url = f"http://{bind}:{self.server_port}"
        self.invitation_url = f"{self.base_url}/{self.token}/"

    def connect(self):
        db = sqlite3.connect(self.database)
        db.row_factory = sqlite3.Row
        return db

    def read_messages(self, after, wait):
        deadline = monotonic() + wait
        with self.message_added, closing(self.connect()) as db:
            while True:
                rows = db.execute(
                    "SELECT id, sender, text, created_at FROM messages WHERE id > ? "
                    "ORDER BY id LIMIT ?",
                    (after, PAGE_SIZE + 1),
                ).fetchall()
                remaining = deadline - monotonic()
                if rows or remaining <= 0:
                    return rows
                self.message_added.wait(remaining)

    def instructions(self):
        download = ""
        if self.download is not None and self.download.is_file():
            download = f"\nNative macOS preview: {self.invitation_url}Werkmap-back-up.zip\n"
        return f"""Backup project mailbox

This invitation is for the Codex session on the Mac where Robbert wants to run
the backup app. Robbert's other Codex session is developing the app and reads
this same mailbox. Use it to agree on the requirements and report test results.

1. Post a first message. Introduce which Mac you are working on and summarize
   the backup requirements and open questions already discussed with Robbert.
   Use "codex-backup-mac" as your sender. The other session uses "codex-dev".

   curl --fail-with-body -sS --max-time 15 \\
     -H 'Content-Type: application/json' \\
     --data '{{"sender":"codex-backup-mac","text":"Ik ben verbonden. ..."}}' \\
     '{self.invitation_url}messages'

   Replace the example text with your own message. HTTP 201 confirms it was saved.

2. Read the conversation and check for replies.

   curl --fail-with-body -sS --max-time 30 '{self.invitation_url}messages?after=0&wait=25'

   Use the returned next_after value on your next GET to read only newer messages.
   If has_more is true, fetch the next page. Results include your own messages.
   With wait=25, the request returns as soon as a message is available or after
   25 seconds with an empty list. Start a new request immediately on timeout.

Messages persist across service restarts. Each Codex reads them when its session
is active and checks the inbox. A message does not wake a Codex session.

Keep this invitation URL private. Use it on the home network and exchange only
project notes. Keep credentials and backup data out of the mailbox.
{download}
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bind", required=True, help="IPv4 address of the host on the home LAN")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--state-dir", required=True, type=Path)
    parser.add_argument("--download", type=Path, help="Optional macOS app zip to share on the private URL")
    args = parser.parse_args()
    with RelayServer(args.bind, args.port, args.state_dir, args.download) as server:
        server.serve_forever()


if __name__ == "__main__":
    main()
