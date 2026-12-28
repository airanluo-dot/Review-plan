#!/usr/bin/env python3
"""Ephemeral loopback-only GitHub/LFS fixture for test_cloud_transport.sh."""
import base64
import hashlib
import http.server
import json
import os
from pathlib import Path
import re
import ssl
import sys
import threading
import time
import uuid
from urllib.parse import urlsplit

ROOT = Path(sys.argv[1]).resolve()
STORE = ROOT / "objects"
STORE.mkdir()
LOCK = threading.Lock()
COUNTERS = {}
INTERVALS = {}
FAKE = "fixture-only-no-credential"
BASIC = "Basic " + base64.b64encode(("x-access-token:" + FAKE).encode()).decode()
SCOPED = "Scoped reviewplan-local"
PROFILE = {"login": "fixture", "id": 42}
REPO = {"owner": PROFILE, "id": 91, "node_id": "RepoNode91", "name": "vault",
        "default_branch": "main", "visibility": "private", "private": True,
        "permissions": {"pull": True, "push": True}}
INSTALL = {"id": 8, "account": PROFILE, "repository_selection": "selected",
           "permissions": {"contents": "write"}}


def original(name, count):
    path = ROOT / name
    sha = hashlib.sha256()
    git = hashlib.sha1(b"blob %d\x00" % count)
    with path.open("xb") as output:
        i = 0
        while count:
            part = (hashlib.sha256(str(i).encode()).digest() * 2048)[:count]
            sha.update(part)
            git.update(part)
            output.write(part)
            i += 1
            count -= len(part)
    return {"oid": sha.hexdigest(), "size": path.stat().st_size, "git": git.hexdigest()}


SMALL = original("fixture.dat", 12 * 1024 * 1024 + 179)
LARGE = original("original.dat", (2 << 30) - 1 if os.getenv("REVIEWPLAN_LFS_STRESS") == "1"
                 else 132 * 1024 * 1024 + 113)
os.rename(ROOT / "fixture.dat", STORE / SMALL["oid"])
TAIL = original("tail.dat", (16 << 20) + 3)
os.rename(ROOT / "tail.dat", STORE / TAIL["oid"])
PREFIX = original("prefix.dat", (1 << 20) + 97)
os.rename(ROOT / "prefix.dat", STORE / PREFIX["oid"])


def event(mode, **changes):
    with LOCK:
        current = COUNTERS.setdefault(mode, {})
        for key, delta in changes.items():
            current[key] = current.get(key, 0) + delta
        current["peak"] = max(current.get("peak", 0), current.get("active", 0))
        scratch = ROOT / ("stats-" + mode + ".tmp")
        scratch.write_text(json.dumps(current), encoding="ascii")
        scratch.replace(scratch.with_suffix(".json"))
        return current.copy()


def covered(mode, start, sent):
    # A retired slow reader may already have served a prefix. Count that
    # prefix, but never count retransmission of buffered bytes as new coverage.
    if not sent:
        return
    with LOCK:
        spans = INTERVALS.setdefault(mode, [])
        spans.append((start, start + sent))
        merged = []
        for lo, hi in sorted(spans):
            if merged and lo <= merged[-1][1]:
                merged[-1] = (merged[-1][0], max(hi, merged[-1][1]))
            else:
                merged.append((lo, hi))
        INTERVALS[mode] = merged
        counts = COUNTERS[mode]
        counts["wireBytes"] = counts.get("wireBytes", 0) + sent
        counts["covered"] = sum(hi - lo for lo, hi in merged)


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for part in iter(lambda: stream.read(1024 * 256), b""):
            digest.update(part)
    return digest.hexdigest()


class Fixture(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass  # No URLs, body or headers in recorded evidence.

    @property
    def path_only(self):
        return urlsplit(self.path).path

    @property
    def mode(self):
        mode = self.headers.get("X-ReviewPlan-Fixture", "cli")
        return mode if re.fullmatch("[a-zA-Z0-9-]{1,32}", mode) else "invalid"

    def reply(self, code=200, value=None, headers=None):
        data = b"" if value is None else json.dumps(value).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/vnd.git-lfs+json")
        self.send_header("Content-Length", str(len(data)))
        for key, field in (headers or {}).items():
            self.send_header(key, field)
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        size = int(self.headers["Content-Length"])
        if size < 0 or size > 1 << 20:
            raise ValueError("unexpected fixture request size")
        return json.loads(self.rfile.read(size))

    def authorized(self, value):
        if self.headers.get("Authorization") == value and not self.headers.get("Cookie"):
            return True
        event(self.mode, authFailure=1)
        self.reply(401, {"message": "fixture authentication required"},
                   {"WWW-Authenticate": "Basic realm=\"fixture\""})
        return False

    def do_POST(self):
        if self.path_only == "/blocked":
            event("blocked", followed=1, retainedAuth=int(bool(self.headers.get("Authorization"))))
            return self.reply(403)
        cli = self.path_only.startswith("/cli/")
        if self.path_only in ["/cli/objects/batch", "/github.com/fixture/vault.git/info/lfs/objects/batch"]:
            if not self.authorized(BASIC):
                return
            request = self.body()
            number = event(self.mode, batch=1)["batch"]
            if self.mode == "redirect-batch":
                event(self.mode, redirected=1)
                return self.reply(308, headers={"Location": BASE + "/blocked"})
            upload = request["operation"] == "upload"
            result = []
            for entry in request["objects"]:
                oid, size = entry["oid"], entry["size"]
                if not re.fullmatch("[0-9a-f]{64}", oid) or not (0 < size <= 2 << 30):
                    return self.reply(422)
                endpoint = BASE + "/cli/objects/" if cli else "https://github-cloud.s3.amazonaws.com/objects/"
                url = endpoint + oid + "?lease=" + str(number)
                obj = {"oid": oid, "size": size, "authenticated": True}
                result.append(obj)
                if upload and (STORE / oid).exists():
                    continue
                if not upload and not (STORE / oid).exists():
                    obj["error"] = {"code": 404, "message": "missing object"}
                    continue
                action = {"href": url, "header": {"Authorization": SCOPED}, "expires_in": 900}
                if self.mode.startswith(("crash-", "resume-", "pause-")):
                    action["header"]["Authorization"] = SCOPED + "-" + self.mode + "-" + str(number)
                    action["href"] += "&generation=" + self.mode
                    if self.mode.startswith("pause-") and number <= 2:
                        # The larger job can fill the whole connection pool.
                        # Delay its smaller sibling's batch to test both orders.
                        if self.mode == "pause-ordered" and oid == SMALL["oid"]:
                            time.sleep(0.160)
                        action["expires_in"] = 1
                if upload:
                    obj["actions"] = {"upload": action, "verify": dict(action, href=endpoint + oid + "/verify")}
                else:
                    obj["actions"] = {"download": action}
            return self.reply(200, {"transfer": "basic", "objects": result, "hash_algo": "sha256"})
        match = re.fullmatch(r"/(?:cli|github-cloud\.s3\.amazonaws\.com)/objects/([0-9a-f]{64})/verify", self.path_only)
        if match and self.authorized(SCOPED):
            body = self.body()
            obj = STORE / match.group(1)
            if obj.is_file() and obj.stat().st_size == body["size"] and sha256(obj) == body["oid"]:
                event(self.mode, verify=1)
                return self.reply()
            return self.reply(422)
        if not match:
            self.reply(404)

    def do_PUT(self):
        match = re.fullmatch(r"/(?:cli|github-cloud\.s3\.amazonaws\.com)/objects/([0-9a-f]{64})", self.path_only)
        if not match:
            return self.reply(404)
        if not self.authorized(SCOPED):
            return
        remaining = int(self.headers.get("Content-Length", -1))
        if not 0 < remaining <= 2 << 30:
            return self.reply(413)
        temporary = STORE / str(uuid.uuid4())
        count = remaining
        digest = hashlib.sha256()
        try:
            with temporary.open("xb") as output:
                while remaining:
                    chunk = self.rfile.read(min(remaining, 256 << 10))
                    if not chunk:
                        return self.reply(422)
                    output.write(chunk)
                    digest.update(chunk)
                    remaining -= len(chunk)
            if digest.hexdigest() != match.group(1):
                return self.reply(422)
            temporary.replace(STORE / match.group(1))
            event(self.mode, put=1, uploaded=count)
            return self.reply()
        finally:
            temporary.unlink(missing_ok=True)

    def do_GET(self):
        path = self.path_only
        if path == "/blocked":
            event("blocked", followed=1, retainedAuth=int(bool(self.headers.get("Authorization"))))
            return self.reply(403)
        if path.startswith("/api.github.com/"):
            if not self.authorized("Bearer " + FAKE):
                return
            if self.mode == "redirect-git":
                event(self.mode, redirected=1)
                return self.reply(302, headers={"Location": BASE + "/blocked"})
            api = path[len("/api.github.com"):]
            responses = {
                "/user": PROFILE,
                "/user/installations": {"total_count": 1, "installations": [INSTALL]},
                "/user/installations/8/repositories": {"total_count": 1, "repositories": [REPO]},
                "/repos/fixture/vault": REPO,
                "/repos/fixture/vault/hash-algorithm": {"hash_algorithm": "sha1"},
            }
            if api in responses:
                return self.reply(200, responses[api])
            if api == "/repos/fixture/vault/git/blobs/" + SMALL["git"]:
                return self.stream(STORE / SMALL["oid"])
            return self.reply(404)
        match = re.fullmatch(r"/(?:cli|github-cloud\.s3\.amazonaws\.com)/objects/([0-9a-f]{64})", path)
        if not match:
            return self.reply(404)
        if self.mode.startswith(("crash-", "resume-", "pause-")):
            match_lease = re.fullmatch(r"lease=(\d+)&generation=" + self.mode, urlsplit(self.path).query)
            if not match_lease:
                event(self.mode, invalidLease=1)
                return self.reply(403)
            if not self.authorized(SCOPED + "-" + self.mode + "-" + match_lease.group(1)):
                return
            if self.mode.startswith("pause-") and int(match_lease.group(1)) <= 2:
                if (ROOT / (self.mode + "-old-grants-revoked")).exists():
                    event(self.mode, staleGrant=1)
                    return self.reply(403)
        elif not self.authorized(SCOPED):
            return
        if self.mode == "expired" and urlsplit(self.path).query == "lease=1":
            event(self.mode, expired=1)
            return self.reply(403)
        if self.mode == "redirect" or self.mode == "redirect-part" and self.headers.get("If-Range"):
            event(self.mode, redirected=1)
            return self.reply(307, headers={"Location": BASE + "/blocked"})
        if self.mode == "limited":
            event(self.mode, limited=1)
            return self.reply(429, headers={"Retry-After": "300"})
        return self.stream(STORE / match.group(1))

    def stream(self, path):
        mode = self.mode
        length = path.stat().st_size
        start, end = 0, length - 1
        tag = '"reviewplan-strong"'
        if mode == "resume-validator":
            tag = '"reviewplan-new-tag"'
        header = self.headers.get("Range")
        partial = bool(header) and mode != "ignored"
        if partial:
            span = re.fullmatch(r"bytes=(\d+)-(\d+)", header)
            if not span:
                return self.reply(416)
            start, end = map(int, span.groups())
            if not 0 <= start <= end < length:
                return self.reply(416)
        probe = start == end == 0
        if partial and not probe and self.headers.get("If-Range") != tag:
            event(mode, validatorFailure=1)
            return self.reply(412)
        if mode == "etag" and partial and not probe:
            tag = '"new-revision"'
        if mode == "weak":
            tag = "W/" + tag
        counter = "probe" if probe else ("part" if partial else "full")
        stats = event(mode, **{counter: 1}, active=1)
        slow = False
        sent = 0
        try:
            if mode == "burst" and not probe:
                # Match the original DropSpace.DownloadTail server: refuse a
                # burst above four simultaneous reads, then allow a retry.
                if stats["active"] > 4:
                    event(mode, rejected=1)
                    return self.reply(429, headers={"Retry-After": "1"})
                time.sleep(0.20)
            if mode == "tail" and end == length - 1:
                tail = event(mode, tails=1)
                if tail["tails"] == 1:
                    slow = True
                else:
                    event(mode, resumedAt=start)
            self.send_response(206 if partial else 200)
            self.send_header("Content-Length", str(end - start + 1))
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("ETag", tag)
            self.send_header("Accept-Ranges", "bytes")
            if mode == "whole-range":
                self.send_header("Content-Range", f"bytes 0-{length - 1}/{length}")
            if mode == "whole-encoding":
                self.send_header("Content-Encoding", "unexpected")
            if partial:
                first = start + 1 if mode == "wrongRange" else start
                self.send_header("Content-Range", f"bytes {first}-{end}/{length}")
            self.end_headers()
            sent = 0
            with path.open("rb") as source:
                source.seek(start)
                while sent < end - start + 1:
                    block = 64 << 10
                    if slow:
                        left_before_tail = length - 131072 - (start + sent)
                        if left_before_tail <= 0:
                            time.sleep(0.10)
                            block = 1024
                        else:
                            block = min(block, left_before_tail)
                    body = source.read(min(end - start + 1 - sent, block))
                    if mode == "corrupt" and not probe and sent == 0:
                        body = bytes((body[0] ^ 1,)) + body[1:]
                    self.wfile.write(body)
                    sent += len(body)
                    if not probe and mode == "interrupt" and stats["part"] == 1 and sent == 131072:
                        event(mode, dropped=1)
                        self.close_connection = True
                        return
                    if mode.startswith("crash-") and not probe:
                        time.sleep(0.08)
                    elif mode == "prefix" and not probe:
                        if sent == 65536:
                            event(mode, firstChunk=1)
                        time.sleep(0.04)
                    elif (mode in ("cancel", "speedCancel", "expand", "shrink", "refreshTag", "same-flight")
                          or mode.startswith("pause-")) and not probe:
                        if sent == 65536:
                            event(mode, firstChunk=1)
                        time.sleep(0.02 if mode in ("cancel", "same-flight", "pause-lease", "pause-ordered") else 0.008)
                    elif not probe and (sent == 65536 or mode == "parallel"):
                        time.sleep(0.005)
            event(mode, transferred=sent, completed=1)
        except (BrokenPipeError, ConnectionResetError, ssl.SSLError):
            event(mode, disconnected=1)
        finally:
            covered(mode, start, sent)
            event(mode, active=-1)


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 128

    def handle_error(self, request, address):
        # Never print a request, path, credential, traceback, or peer address.
        event("server", closed=1)


server = Server(("127.0.0.1", 0), Fixture)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.minimum_version = ssl.TLSVersion.TLSv1_2
context.load_cert_chain(ROOT / "leaf.crt", ROOT / "leaf.key")
server.socket = context.wrap_socket(server.socket, server_side=True)
BASE = f"https://127.0.0.1:{server.server_port}"
(ROOT / "session.json").write_text(json.dumps({"port": server.server_port, "small": SMALL,
                                              "large": LARGE, "tail": TAIL, "prefix": PREFIX}))
server.serve_forever()
