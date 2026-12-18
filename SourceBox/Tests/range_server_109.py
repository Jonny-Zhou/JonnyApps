#!/usr/bin/env python3
"""SourceBox 1.0.9 download-engine verification (Python mirrors, real HTTP).

Background: the 1.0.8 engine used one background URLSession with up to
12 fixed slices; on device it reached 1.9 MB/s vs FluxDown's 20.2 MB/s
(31 connections) on the same GitHub Releases link. Root cause: HTTP/2
multiplexing squeezed the slices onto ~1 TCP connection, and the CDN
throttles per connection, so connection count multiplies throughput.

1.0.9 redesign (implemented in Swift in parallel; mirrored here):
  * multi-URLSession pool, up to 32 real TCP connections
  * ramp: start 4 workers, 2 s eval window; throughput gain > x1.05
    doubles workers; gain < x0.5 is a collapse -> roll back to the
    previous worker count and learn a per-domain cap (24 h TTL);
    no-gain -> soft freeze 30 s, then +1 probe (max 2 probes,
    probe budget 6)
  * uncap: at the worker ceiling with near-linear gain (efficiency
    >= 0.8) the ceiling doubles, max 32
  * work-stealing segment splits: split the latest-ETA segment at a
    DEMS rate-balanced point; split thresholds 512 KB / 1 MB / 2 MB
    by aggregate throughput tier; tail micro-split 64 KB when max
    remaining >= 128 KB; proactive split check every 2 s
  * segment map persisted every 3 s; segment offsets advance only to
    fsync-covered bytes (here: fully received 64 KB chunks)
  * segment retry 5x with backoff 2/4/8/16 s; chunk stall 5 s ->
    disconnect; displayed speed = 1 s window EMA, alpha 0.4

This file stands up a local throttled Range HTTP server (stdlib only)
and two Python engine mirrors that make real HTTP requests
(threads = connections):

  Engine108: 12 fixed slices, but all slices share ONE effective
    connection (transfers serialized through a single connection at a
    time) — the HTTP/2-multiplex squeeze, modelled client-side.
  Engine109: the 1.0.9 design above.

Server (127.0.0.1, ephemeral port):
  * deterministic position-dependent payload (splice-detectable),
    Range support (206 + Content-Range), ETag / Last-Modified
  * per-connection throttle 512 KiB/s + 5 ms request latency — the
    GitHub-CDN-like regime where connection count multiplies speed
  * /redirect/file -> 302 -> /final/file (Range honored only on final)
  * /missing -> 404
  * penalty mode: > 8 concurrent transfers collapses per-connection
    rate to 32 KiB/s (punitive throttling, FluxDown's 59->2 MB/s case)
  * logs every request (path, Range, status, bytes sent, concurrency)
    and tracks max concurrent transfers

Tests:
  1 throughput  1.0.8 vs 1.0.9 on the per-connection-throttle server;
                expect 1.0.9 >= 6x faster, ramp trace 4->8->16->32
  2 penalty     1.0.9 must detect collapse (< x0.5), roll back, learn
                domain cap 8, and finish (post-rollback throughput)
                at >= 0.7x the 8-connection optimum
  3 resume      pause at ~30% (persist segment map JSON), resume:
                resumed requests cover ONLY missing ranges; no
                fsynced byte re-requested; re-requested un-fsynced
                tail < one 64 KB chunk per in-flight segment;
                final SHA256 == source
  4 etag flip   ETag+content change mid-pause -> clean restart,
                final hash == new content, no splice
  5 redirect    download via /redirect/file; 206s only on /final/file
  6 404         HTTP 404 surfaced immediately (< 5 s), no hang

File sizes differ per test so total runtime stays < ~3 min: the
throughput test uses 40 MiB and the penalty test 32 MiB (large
enough for the ramp to reach 32 workers and for the 1.0.8 baseline
to be meaningful), the correctness tests use 4-8 MiB.

Caveat: this verifies the engine *design* (ramp, rollback, splitting,
resume planning) against a local server with the stated throttle
regimes. It does not exercise URLSession, background sessions, or
real CDN behavior.

Run:  python3 range_server_109.py
Writes output/engine_109_test.json and output/engine_109_test.log.
Exit code 0 = all tests passed.
"""

import hashlib
import http.client
import json
import select
import socket
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

# --- Config -------------------------------------------------------------

THROTTLE_BPS = 512 * 1024          # per TCP connection
PENALTY_BPS = 32 * 1024            # per connection when penalized
PENALTY_THRESHOLD = 8              # concurrent transfers above this -> penalty
REQUEST_LATENCY = 0.005            # s, small per-request latency
SERVER_CHUNK = 16 * 1024
CLIENT_CHUNK = 64 * 1024           # fsync unit: offsets advance per full chunk
CLIENT_SUBCHUNK = 16 * 1024
STALL_TIMEOUT = 5.0                # s without bytes -> disconnect + retry
RETRY_BACKOFFS = [2, 4, 8, 16]     # segment retry backoff ladder
MAX_RETRIES = 5

MIB = 1024 * 1024
THROUGHPUT_TOTAL = 40 * MIB
PENALTY_TOTAL = 32 * MIB
RESUME_TOTAL = 8 * MIB
ETAG_TOTAL = 6 * MIB
REDIRECT_TOTAL = 4 * MIB

LAST_MODIFIED = "Wed, 01 Jan 2025 00:00:00 GMT"
OUT_DIR = Path(__file__).parent / "output"

LOG_LINES = []


def log(msg=""):
    print(msg, flush=True)
    LOG_LINES.append(str(msg))


def mib_s(bps):
    return round(bps / MIB, 3)


# --- Payload ------------------------------------------------------------

def make_payload(tag: bytes, total: int) -> bytes:
    """Deterministic, position-dependent payload (splice-detectable)."""
    out = bytearray()
    counter = 0
    while len(out) < total:
        out.extend(hashlib.sha256(tag + counter.to_bytes(4, "little")).digest() * 32)
        counter += 1
    return bytes(out[:total])


# --- Server -------------------------------------------------------------

class ServerState:
    def __init__(self):
        self.payload = b""
        self.etag = '"v0"'
        self.penalty_mode = False
        self.log = []
        self.lock = threading.Lock()
        self.active_handlers = 0
        self.active_transfers = 0     # GET body transfers in flight
        self.max_concurrent = 0

    def set_payload(self, tag: bytes, total: int, etag: str):
        self.payload = make_payload(tag, total)
        self.etag = etag
        return hashlib.sha256(self.payload).hexdigest()

    def wait_idle(self, timeout=15.0):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            with self.lock:
                if self.active_handlers == 0:
                    return
            time.sleep(0.01)
        raise TimeoutError("server handlers did not drain")

    def reset_log(self):
        with self.lock:
            self.log = []
            self.max_concurrent = 0

    def entries(self, method=None):
        with self.lock:
            out = [dict(e) for e in self.log]
        if method:
            out = [e for e in out if e["method"] == method]
        return out

    def body_bytes(self):
        return sum(e["bytes_sent"] for e in self.entries("GET"))


STATE = ServerState()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _send_headers(self, status, length, content_range=None, location=None):
        self.send_response(status)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("ETag", STATE.etag)
        self.send_header("Last-Modified", LAST_MODIFIED)
        if content_range is not None:
            self.send_header("Content-Range", content_range)
        if location is not None:
            self.send_header("Location", location)
        self.send_header("Content-Length", str(length))
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

    def _record(self, method, path, range_header, status, sent,
                req_start=None, req_end=None, concurrent=0,
                send_start=None, send_end=None, aborted=False):
        with STATE.lock:
            STATE.log.append({
                "method": method, "path": path, "range": range_header,
                "status": status, "bytes_sent": sent,
                "req_start": req_start, "req_end": req_end,
                "concurrent_at_start": concurrent,
                "send_start": send_start, "send_end": send_end,
                "aborted": aborted,
            })

    def _wait_or_disconnect(self, delay):
        """Pacing wait that notices a client disconnect promptly.

        A real server learns about FIN/RST via its event loop within
        ~a millisecond; a sleep-based pacing loop would otherwise
        count zombie handlers as concurrent connections for up to a
        whole pacing interval (0.5 s at penalty rate) and keep the
        penalty triggered for surviving workers. Returns True if the
        client went away.
        """
        end = time.monotonic() + delay
        while True:
            remaining = end - time.monotonic()
            if remaining <= 0:
                return False
            readable, _, _ = select.select([self.connection], [], [],
                                           min(remaining, 0.005))
            if readable:
                try:
                    peek = self.connection.recv(1, socket.MSG_PEEK)
                except OSError:
                    return True
                if peek == b"":
                    return True

    def do_HEAD(self):
        path = self.path
        if path == "/redirect/file":
            self._send_headers(302, 0, location="/final/file")
            self._record("HEAD", path, self.headers.get("Range"), 302, 0)
            return
        if path != "/final/file":
            self._send_headers(404, 0)
            self._record("HEAD", path, self.headers.get("Range"), 404, 0)
            return
        self._send_headers(200, len(STATE.payload))
        self._record("HEAD", path, self.headers.get("Range"), 200, 0)

    def do_GET(self):
        with STATE.lock:
            STATE.active_handlers += 1
        try:
            self._do_get()
        finally:
            with STATE.lock:
                STATE.active_handlers -= 1

    def _do_get(self):
        path = self.path
        range_header = self.headers.get("Range")
        if path == "/redirect/file":
            # Range is NOT honored here; redirect is returned either way.
            self._send_headers(302, 0, location="/final/file")
            self._record("GET", path, range_header, 302, 0)
            return
        if path != "/final/file":
            self._send_headers(404, 0)
            self._record("GET", path, range_header, 404, 0)
            return

        payload = STATE.payload
        start, end = 0, len(payload) - 1
        status = 200
        content_range = None
        if range_header and range_header.startswith("bytes="):
            spec = range_header[len("bytes="):]
            lo, _, hi = spec.partition("-")
            start = int(lo) if lo else 0
            end = int(hi) if hi else len(payload) - 1
            end = min(end, len(payload) - 1)
            status = 206
            content_range = f"bytes {start}-{end}/{len(payload)}"
        body = payload[start:end + 1]

        sent = 0
        send_start = None
        send_end = None
        aborted = False
        concurrent = 0
        counted = False
        try:
            time.sleep(REQUEST_LATENCY)
            self._send_headers(status, len(body), content_range)
            # Concurrency counts bodies actually being sent: the slot
            # is taken at the first body write and released at the
            # last, so connection setup/teardown races do not inflate
            # the count a penalty regime would act on.
            with STATE.lock:
                STATE.active_transfers += 1
                concurrent = STATE.active_transfers
                STATE.max_concurrent = max(STATE.max_concurrent, concurrent)
            counted = True
            # Deadline pacing: each chunk advances the next-write
            # deadline by len/rate, so sleep overshoot and write time
            # do not accumulate into a slower-than-nominal rate. No
            # pacing sleep after the final chunk — the handler must
            # release its concurrency slot as soon as the body is sent,
            # otherwise finished transfers linger and (in penalty
            # mode) keep the penalty triggered for surviving workers.
            deadline = time.monotonic()
            for offset in range(0, len(body), SERVER_CHUNK):
                chunk = body[offset:offset + SERVER_CHUNK]
                self.wfile.write(chunk)
                self.wfile.flush()
                sent += len(chunk)
                now = time.monotonic()
                if send_start is None:
                    send_start = now
                send_end = now
                if offset + len(chunk) < len(body):
                    with STATE.lock:
                        active = STATE.active_transfers
                    rate = PENALTY_BPS if (STATE.penalty_mode
                                           and active > PENALTY_THRESHOLD) else THROTTLE_BPS
                    deadline += len(chunk) / rate
                    delay = deadline - time.monotonic()
                    if delay > 0 and self._wait_or_disconnect(delay):
                        aborted = True
                        break
        except (BrokenPipeError, ConnectionResetError):
            aborted = True  # client paused / retired / split-aborted mid-transfer
        finally:
            if counted:
                with STATE.lock:
                    STATE.active_transfers -= 1
            self._record("GET", path, range_header, status, sent,
                         req_start=start, req_end=end, concurrent=concurrent,
                         send_start=send_start, send_end=send_end, aborted=aborted)


# --- Interval helpers ---------------------------------------------------

def merge_intervals(intervals):
    """intervals: list of (start, end) inclusive. Returns merged sorted list."""
    merged = []
    for s, e in sorted(intervals):
        if e < s:
            continue
        if merged and s <= merged[-1][1] + 1:
            merged[-1] = (merged[-1][0], max(merged[-1][1], e))
        else:
            merged.append((s, e))
    return merged


def intervals_bytes(intervals):
    return sum(e - s + 1 for s, e in merge_intervals(intervals))


def intervals_disjoint(a_list, b_list):
    a = merge_intervals(a_list)
    b = merge_intervals(b_list)
    i = j = 0
    while i < len(a) and j < len(b):
        if a[i][1] < b[j][0]:
            i += 1
        elif b[j][1] < a[i][0]:
            j += 1
        else:
            return False
    return True


def complement(intervals, total):
    merged = merge_intervals(intervals)
    out = []
    cursor = 0
    for s, e in merged:
        if s > cursor:
            out.append((cursor, s - 1))
        cursor = max(cursor, e + 1)
    if cursor < total:
        out.append((cursor, total - 1))
    return out


def max_sending_overlap(entries):
    """Max number of response bodies being sent at the same instant.

    Computed from per-request [send_start, send_end] timestamps (first
    to last body write). Ends sort before starts at equal timestamps,
    so back-to-back sequential transfers count as 1, not 2.
    """
    events = []
    for e in entries:
        if e.get("send_start") is None:
            continue
        events.append((e["send_start"], 1))
        events.append((e["send_end"], -1))
    events.sort(key=lambda ev: (ev[0], ev[1]))
    current = peak = 0
    for _, delta in events:
        current += delta
        peak = max(peak, current)
    return peak


# --- HTTP client helpers ------------------------------------------------

class HttpError(Exception):
    def __init__(self, status, path):
        super().__init__(f"HTTP {status} for {path}")
        self.status = status
        self.path = path


class DownloadError(Exception):
    pass


def head_request(port, path):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=STALL_TIMEOUT)
    try:
        conn.request("HEAD", path, headers={"Connection": "close"})
        resp = conn.getresponse()
        resp.read()
        headers = {k.lower(): v for k, v in resp.getheaders()}
        return resp.status, headers
    finally:
        conn.close()


def resolve_final(port, path):
    """Follow redirects with HEAD (no Range). Returns (final_path, headers).

    Raises HttpError immediately on 4xx/5xx — this is how a 404 surfaces
    with no hang. Segment Range requests then go straight to the final
    URL, so Range is only ever honored/served there.
    """
    current = path
    for _ in range(6):
        status, headers = head_request(port, current)
        if status in (301, 302, 303, 307, 308):
            location = headers.get("location")
            if not location:
                raise DownloadError(f"redirect without Location from {current}")
            current = location
            continue
        if status >= 400:
            raise HttpError(status, current)
        if status != 200:
            raise DownloadError(f"unexpected HEAD status {status} for {current}")
        return current, headers
    raise DownloadError("too many redirects")


# --- 1.0.8 mirror -------------------------------------------------------

def download_108(port, path, slices=12):
    """1.0.8 mirror: 12 fixed slices sharing ONE effective connection.

    Slices are fetched strictly one at a time (a single connection is
    ever in flight), modelling the HTTP/2-multiplex squeeze onto ~1
    TCP connection. Per-connection throttle therefore caps the whole
    download at one connection's rate.
    """
    final_path, headers = resolve_final(port, path)
    total = int(headers["content-length"])
    buffer = bytearray(total)
    slice_size = (total + slices - 1) // slices
    started = time.monotonic()
    requests = 0
    for i in range(slices):
        start = i * slice_size
        end = min(total - 1, start + slice_size - 1)
        if start > end:
            break
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=STALL_TIMEOUT)
        try:
            conn.request("GET", final_path, headers={
                "Range": f"bytes={start}-{end}", "Connection": "close"})
            resp = conn.getresponse()
            if resp.status >= 400:
                raise HttpError(resp.status, final_path)
            assert resp.status == 206, f"expected 206, got {resp.status}"
            data = resp.read()
            requests += 1
        finally:
            conn.close()
        assert len(data) == end - start + 1, "short read in 1.0.8 mirror"
        buffer[start:end + 1] = data
    elapsed = time.monotonic() - started
    return {
        "elapsed_seconds": round(elapsed, 3),
        "throughput_mib_s": mib_s(total / elapsed),
        "throughput_mb_s": round(total / elapsed / 1e6, 3),
        "sha256": hashlib.sha256(bytes(buffer)).hexdigest(),
        "slices": slices,
        "effective_connections": 1,
        "requests": requests,
        "final_path": final_path,
    }


# --- 1.0.9 mirror -------------------------------------------------------

class Segment:
    __slots__ = ("start", "end", "written", "claimed_by", "retries",
                 "rate", "last_flush_t", "discarded_tail", "was_active")

    def __init__(self, start, end, written=0):
        self.start = start
        self.end = end
        self.written = written
        self.claimed_by = None
        self.retries = 0
        self.rate = 0.0
        self.last_flush_t = None
        self.discarded_tail = 0
        self.was_active = False

    @property
    def length(self):
        return self.end - self.start + 1

    @property
    def remaining(self):
        return self.length - self.written

    @property
    def is_complete(self):
        return self.written >= self.length

    @property
    def offset(self):
        return self.start + self.written


class Engine109:
    """Python mirror of the 1.0.9 engine design (see module docstring)."""

    def __init__(self, port, path, persist_map_path=None, domain_caps=None,
                 initial_workers=4, ceiling=8, max_workers=32,
                 eval_window=2.0, pause_at_fraction=None,
                 initial_segment_size=4 * MIB, state=None):
        self.port = port
        self.path = path
        self.persist_map_path = Path(persist_map_path) if persist_map_path else None
        self.domain_caps = domain_caps if domain_caps is not None else {}
        self.host_key = "127.0.0.1"
        self.initial_workers = initial_workers
        self.ceiling = ceiling
        self.max_workers = max_workers
        self.eval_window = eval_window
        self.pause_at_fraction = pause_at_fraction
        self.initial_segment_size = initial_segment_size
        self.state = state  # measurement only (server concurrency samples)

        self.lock = threading.Lock()
        self.stop_event = threading.Event()
        self.segments = []
        self.buffer = bytearray()
        self.total = 0
        self.etag = None
        self.final_path = None
        self.restart_reason = None

        self.target_workers = initial_workers
        self.workers = {}            # id -> Thread
        self.retire_ids = set()
        self.next_worker_id = 0
        self.active_conns = {}       # worker id -> HTTPConnection
        self.idle_workers = 0

        self.trace = []
        self.splits = 0
        self.split_events = []
        self.retries_total = 0
        self.speed_samples = []      # {t, instant_mib_s, ema_mib_s}
        self.speed_ema_bps = None
        self.timeline = []           # {t, target_workers, active_workers, server_active}
        self.error = None
        self.paused = False
        self.t0 = None

    # -- setup ----------------------------------------------------------

    def _now(self):
        return time.monotonic() - self.t0

    def _trace(self, event, **kw):
        entry = {"t": round(self._now(), 3), "event": event,
                 "workers": self.target_workers, "ceiling": self.ceiling,
                 "bytes_done": self._bytes_done()}
        entry.update(kw)
        self.trace.append(entry)

    def _bytes_done(self):
        with self.lock:
            return sum(s.written for s in self.segments)

    def _setup_fresh(self):
        self.buffer = bytearray(self.total)
        self.segments = []
        start = 0
        while start < self.total:
            end = min(self.total - 1, start + self.initial_segment_size - 1)
            self.segments.append(Segment(start, end))
            start = end + 1

    def _load_persisted(self):
        data = json.loads(self.persist_map_path.read_text())
        part_path = Path(str(self.persist_map_path) + ".part")
        self.buffer = bytearray(part_path.read_bytes())
        assert len(self.buffer) == self.total, "part file length mismatch"
        self.segments = [Segment(s["start"], s["end"], s["written"])
                         for s in data["segments"]]
        return data

    def persist(self):
        if not self.persist_map_path:
            return
        with self.lock:
            snapshot = {
                "total": self.total,
                "etag": self.etag,
                "final_path": self.final_path,
                "saved_at": time.time(),
                "domain_cap": self.domain_caps.get(self.host_key, {}).get("cap"),
                "segments": [{"start": s.start, "end": s.end, "written": s.written}
                             for s in self.segments],
            }
            buffer_copy = bytes(self.buffer)
        tmp = Path(str(self.persist_map_path) + ".tmp")
        tmp.write_text(json.dumps(snapshot, indent=2))
        tmp.replace(self.persist_map_path)
        Path(str(self.persist_map_path) + ".part").write_bytes(buffer_copy)

    # -- splitting ------------------------------------------------------

    def _split_threshold(self):
        agg = self.speed_ema_bps or (self.target_workers * THROTTLE_BPS)
        if agg >= 8 * MIB:
            return 512 * 1024
        if agg >= 2 * MIB:
            return 1 * MIB
        return 2 * MIB

    def _try_split(self, reason):
        """Split the latest-ETA active segment. Caller holds no lock.

        Returns the new Segment or None. DEMS rate-balanced point:
        split the remaining bytes in proportion to stealer vs owner
        rates so both finish together; tail micro-split carves a
        64 KB piece when remaining >= 128 KB but below threshold.
        """
        with self.lock:
            agg = self.speed_ema_bps or (self.target_workers * THROTTLE_BPS)
            avg_rate = max(agg / max(1, self.target_workers), 1024)
            threshold = self._split_threshold()
            best = None
            best_eta = -1.0
            for seg in self.segments:
                if seg.is_complete or seg.claimed_by is None:
                    continue
                remaining = seg.remaining
                if remaining < 128 * 1024:
                    continue
                rate = seg.rate if seg.rate > 0 else avg_rate
                eta = remaining / rate
                if eta > best_eta:
                    best_eta = eta
                    best = seg
            if best is None:
                return None
            remaining = best.remaining
            cur = best.offset
            if remaining >= threshold:
                owner_rate = best.rate if best.rate > 0 else avg_rate
                stealer_rate = avg_rate
                fraction = stealer_rate / (owner_rate + stealer_rate)
                split_at = cur + int(remaining * fraction)
                split_at = (split_at // CLIENT_CHUNK) * CLIENT_CHUNK
                split_at = max(cur + CLIENT_CHUNK, min(split_at, best.end - CLIENT_CHUNK + 1))
                kind = "dems"
            else:
                # Tail micro-split: carve the last 64 KB.
                split_at = best.end - CLIENT_CHUNK + 1
                if split_at < cur + CLIENT_CHUNK:
                    split_at = cur + CLIENT_CHUNK
                kind = "tail_micro"
            if split_at <= cur or split_at > best.end:
                return None
            new_seg = Segment(split_at, best.end)
            best.end = split_at - 1
            self.segments.append(new_seg)
            self.splits += 1
            self.split_events.append({
                "t": round(self._now(), 3), "reason": reason, "kind": kind,
                "split_at": split_at, "owner_remaining": best.remaining,
                "new_segment_bytes": new_seg.length,
                "threshold": threshold,
            })
            return new_seg

    # -- workers --------------------------------------------------------

    def _claim_segment(self, worker_id):
        with self.lock:
            for seg in self.segments:
                if not seg.is_complete and seg.claimed_by is None:
                    seg.claimed_by = worker_id
                    seg.was_active = True
                    return seg
        return None

    def _release(self, seg):
        with self.lock:
            seg.claimed_by = None

    def _close_conn(self, worker_id):
        conn = self.active_conns.get(worker_id)
        if conn is None:
            return
        try:
            if conn.sock is not None:
                conn.sock.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        try:
            conn.close()
        except Exception:
            pass

    def _transfer(self, worker_id, seg):
        """Fetch seg's missing bytes. Returns 'done'|'retire'|'stop'|'retry'."""
        while True:
            with self.lock:
                cur = seg.offset
                req_end = seg.end
                if seg.is_complete:
                    return "done"
            conn = http.client.HTTPConnection("127.0.0.1", self.port,
                                              timeout=STALL_TIMEOUT)
            self.active_conns[worker_id] = conn
            partial = bytearray()   # un-fsynced tail (< CLIENT_CHUNK)
            try:
                conn.request("GET", self.final_path, headers={
                    "Range": f"bytes={cur}-{req_end}", "Connection": "close"})
                resp = conn.getresponse()
                if resp.status >= 400:
                    raise HttpError(resp.status, self.final_path)
                if resp.status != 206:
                    raise DownloadError(f"expected 206, got {resp.status}")
                while True:
                    if self.stop_event.is_set():
                        seg.discarded_tail = len(partial)
                        return "stop"
                    if worker_id in self.retire_ids:
                        seg.discarded_tail = len(partial)
                        return "retire"
                    chunk = resp.read(CLIENT_SUBCHUNK)
                    if not chunk:
                        break  # EOF
                    partial.extend(chunk)
                    if len(partial) >= CLIENT_CHUNK:
                        outcome = self._flush(seg, partial)
                        partial = bytearray()
                        if outcome == "done":
                            return "done"
                # EOF: flush whatever remains (final partial chunk at
                # segment end is fsync-covered once fully received).
                if partial:
                    outcome = self._flush(seg, partial)
                    partial = bytearray()
                    if outcome == "done":
                        return "done"
                with self.lock:
                    complete = seg.is_complete
                if complete:
                    return "done"
                if self.stop_event.is_set():
                    seg.discarded_tail = len(partial)
                    return "stop"
                if worker_id in self.retire_ids:
                    seg.discarded_tail = len(partial)
                    return "retire"
                raise DownloadError("short read: EOF before segment end")
            except HttpError:
                raise
            except Exception:
                if self.stop_event.is_set():
                    seg.discarded_tail = len(partial)
                    return "stop"
                if worker_id in self.retire_ids:
                    seg.discarded_tail = len(partial)
                    return "retire"
                return "retry"
            finally:
                self.active_conns.pop(worker_id, None)
                try:
                    conn.close()
                except Exception:
                    pass

    def _flush(self, seg, data):
        """Write a received chunk to the buffer; advance fsynced offset.

        Only bytes up to the segment's *current* end are written — if
        the segment was split while this chunk was in flight, the
        excess beyond the new end is discarded (the stealer owns it).
        """
        with self.lock:
            allowed = seg.end + 1 - seg.offset
            if allowed <= 0:
                return "done"
            write_n = min(len(data), allowed)
            start = seg.offset
            self.buffer[start:start + write_n] = data[:write_n]
            seg.written += write_n
            now = time.monotonic()
            if seg.last_flush_t is not None:
                dt = now - seg.last_flush_t
                if dt > 0:
                    rate = write_n / dt
                    seg.rate = rate if seg.rate == 0 else 0.5 * seg.rate + 0.5 * rate
            seg.last_flush_t = now
            return "done" if seg.is_complete else "more"

    def _worker_loop(self, worker_id):
        try:
            while not self.stop_event.is_set():
                if worker_id in self.retire_ids:
                    return
                seg = self._claim_segment(worker_id)
                if seg is None:
                    # Work-stealing: split the latest-ETA segment.
                    if self._try_split("steal") is not None:
                        continue
                    with self.lock:
                        self.idle_workers += 1
                    time.sleep(0.05)
                    with self.lock:
                        self.idle_workers -= 1
                    with self.lock:
                        all_done = all(s.is_complete for s in self.segments)
                    if all_done:
                        return
                    continue
                outcome = self._transfer(worker_id, seg)
                if outcome == "done":
                    self._release(seg)
                    continue
                if outcome == "stop":
                    return
                if outcome == "retire":
                    self._release(seg)
                    return
                # retry with backoff ladder (2/4/8/16 s), max 5 retries
                seg.retries += 1
                with self.lock:
                    self.retries_total += 1
                if seg.retries > MAX_RETRIES:
                    self.error = DownloadError(
                        f"segment {seg.start}-{seg.end} exceeded {MAX_RETRIES} retries")
                    self.stop_event.set()
                    return
                backoff = RETRY_BACKOFFS[min(seg.retries - 1, len(RETRY_BACKOFFS) - 1)]
                self.stop_event.wait(backoff)
                # loop: same segment still claimed by this worker
                outcome = self._transfer(worker_id, seg)
                while outcome == "retry":
                    seg.retries += 1
                    with self.lock:
                        self.retries_total += 1
                    if seg.retries > MAX_RETRIES:
                        self.error = DownloadError(
                            f"segment {seg.start}-{seg.end} exceeded {MAX_RETRIES} retries")
                        self.stop_event.set()
                        return
                    backoff = RETRY_BACKOFFS[min(seg.retries - 1, len(RETRY_BACKOFFS) - 1)]
                    self.stop_event.wait(backoff)
                    outcome = self._transfer(worker_id, seg)
                if outcome == "done":
                    self._release(seg)
                    continue
                if outcome == "retire":
                    self._release(seg)
                return
        except HttpError as exc:
            self.error = exc
            self.stop_event.set()

    # -- worker pool management -----------------------------------------

    def _spawn_workers(self):
        while len([w for w in self.workers if w not in self.retire_ids]) < self.target_workers:
            wid = self.next_worker_id
            self.next_worker_id += 1
            thread = threading.Thread(target=self._worker_loop, args=(wid,), daemon=True)
            self.workers[wid] = thread
            thread.start()

    def _set_target_workers(self, new_target, action, **kw):
        old = self.target_workers
        self.target_workers = new_target
        if new_target < old:
            active_ids = sorted(w for w in self.workers if w not in self.retire_ids)
            for wid in active_ids[new_target:]:
                self.retire_ids.add(wid)
                self._close_conn(wid)
        self._trace(action, from_workers=old, to_workers=new_target, **kw)
        self._spawn_workers()

    # -- ramp controller --------------------------------------------------

    def download(self, resume=False):
        self.t0 = time.monotonic()
        self.final_path, headers = resolve_final(self.port, self.path)
        self.total = int(headers["content-length"])
        self.etag = headers.get("etag")

        learned = self.domain_caps.get(self.host_key)
        if learned and time.time() - learned["learned_at"] < 24 * 3600:
            self.ceiling = min(self.ceiling, learned["cap"])
            self.target_workers = min(self.target_workers, learned["cap"])

        if resume and self.persist_map_path and self.persist_map_path.exists():
            saved = self._load_persisted()
            if saved.get("etag") != self.etag or saved.get("total") != self.total:
                # Validator changed under the paused job: clean restart.
                self.restart_reason = "etag_mismatch"
                self._trace("restart_clean", saved_etag=saved.get("etag"),
                            current_etag=self.etag)
                self._setup_fresh()
            else:
                self._trace("resume_reuse", segments=len(self.segments))
        else:
            self._setup_fresh()

        self._trace("start", total=self.total, final_path=self.final_path)
        self._spawn_workers()

        last_eval_t = self._now()
        last_eval_bytes = self._bytes_done()
        prev_window_thr = None
        prev_window_workers = self.target_workers
        workers_at_window_start = self.target_workers
        last_speed_t = self._now()
        last_speed_bytes = self._bytes_done()
        last_persist_t = self._now()
        last_split_t = self._now()
        last_timeline_t = 0.0
        freeze_until = None
        probes_used = 0
        probe_budget = 6
        collapse_events = []

        while True:
            time.sleep(0.02)
            now = self._now()
            done_bytes = self._bytes_done()
            with self.lock:
                all_done = all(s.is_complete for s in self.segments)

            if now - last_timeline_t >= 0.5:
                last_timeline_t = now
                server_active = None
                if self.state is not None:
                    with self.state.lock:
                        server_active = self.state.active_transfers
                self.timeline.append({
                    "t": round(now, 2), "target_workers": self.target_workers,
                    "bytes_done": done_bytes, "server_active": server_active,
                })

            # Pause trigger (~30% for the resume test).
            if (self.pause_at_fraction is not None
                    and done_bytes >= self.pause_at_fraction * self.total
                    and not all_done):
                self.paused = True
                self.stop_event.set()
                for wid in list(self.active_conns):
                    self._close_conn(wid)
                self._trace("pause", bytes_done=done_bytes)
                break

            if self.error is not None:
                break
            if all_done:
                break

            # 1 s speed sampling, EMA alpha 0.4.
            if now - last_speed_t >= 1.0:
                instant = (done_bytes - last_speed_bytes) / (now - last_speed_t)
                self.speed_ema_bps = (instant if self.speed_ema_bps is None
                                      else 0.4 * instant + 0.6 * self.speed_ema_bps)
                self.speed_samples.append({
                    "t": round(now, 2),
                    "instant_mib_s": mib_s(instant),
                    "ema_mib_s": mib_s(self.speed_ema_bps),
                    "workers": self.target_workers,
                })
                last_speed_t = now
                last_speed_bytes = done_bytes

            # Segment map persisted every 3 s.
            if now - last_persist_t >= 3.0:
                self.persist()
                last_persist_t = now

            # Proactive split check every 2 s.
            if now - last_split_t >= 2.0:
                last_split_t = now
                with self.lock:
                    idle = self.idle_workers
                    unclaimed = any(not s.is_complete and s.claimed_by is None
                                    for s in self.segments)
                if idle > 0 and not unclaimed:
                    for _ in range(idle):
                        if self._try_split("proactive") is None:
                            break

            # Ramp evaluation every 2 s.
            if now - last_eval_t >= self.eval_window:
                window_thr = (done_bytes - last_eval_bytes) / (now - last_eval_t)
                remaining = self.total - done_bytes
                # Only the last MiB is a tail: ramp decisions follow
                # the gain rules until the download is essentially done.
                tail = remaining < 1 * MIB
                if tail:
                    self._trace("ramp_eval", window_throughput_mib_s=mib_s(window_thr),
                                action="tail_skip")
                elif prev_window_thr is None:
                    # First window: probe-double from the start count.
                    new_target = min(self.ceiling, self.target_workers * 2)
                    self._set_target_workers(
                        new_target, "ramp_probe_double",
                        window_throughput_mib_s=mib_s(window_thr))
                else:
                    gain = window_thr / prev_window_thr if prev_window_thr > 0 else 0.0
                    worker_ratio = (workers_at_window_start / prev_window_workers
                                    if prev_window_workers else 1.0)
                    if gain < 0.5 and worker_ratio > 1.0:
                        # Collapse: roll back + learn per-domain cap.
                        rollback_to = prev_window_workers
                        self.domain_caps[self.host_key] = {
                            "cap": rollback_to, "learned_at": time.time(),
                            "ttl_seconds": 24 * 3600,
                        }
                        self.ceiling = rollback_to
                        collapse_events.append({
                            "t": round(now, 3), "gain": round(gain, 3),
                            "from_workers": workers_at_window_start,
                            "to_workers": rollback_to,
                            "window_throughput_mib_s": mib_s(window_thr),
                            "prev_window_throughput_mib_s": mib_s(prev_window_thr),
                            "bytes_done": done_bytes,
                        })
                        self._set_target_workers(
                            rollback_to, "collapse_rollback",
                            gain=round(gain, 3),
                            window_throughput_mib_s=mib_s(window_thr),
                            domain_cap=rollback_to)
                        freeze_until = None
                    elif gain > 1.05:
                        efficiency = gain / worker_ratio if worker_ratio > 1.0 else gain
                        capped = self.domain_caps.get(self.host_key, {}).get("cap")
                        if capped is not None and self.target_workers >= capped:
                            self._trace("ramp_eval", gain=round(gain, 3),
                                        action="hold_at_learned_cap")
                        else:
                            if self.target_workers >= self.ceiling:
                                if efficiency >= 0.8 and self.ceiling < self.max_workers:
                                    self.ceiling = min(self.max_workers, self.ceiling * 2)
                                    self._trace("uncap_ceiling", efficiency=round(efficiency, 3))
                            new_target = min(self.ceiling, self.target_workers * 2,
                                             self.max_workers)
                            if new_target > self.target_workers:
                                self._set_target_workers(
                                    new_target, "ramp_double",
                                    gain=round(gain, 3), efficiency=round(efficiency, 3),
                                    window_throughput_mib_s=mib_s(window_thr))
                            else:
                                self._trace("ramp_eval", gain=round(gain, 3),
                                            action="at_ceiling")
                    else:
                        # No-gain: soft freeze 30 s, then +1 probes.
                        if freeze_until is None:
                            freeze_until = now + 30.0
                            self._trace("ramp_eval", gain=round(gain, 3),
                                        action="soft_freeze_30s")
                        elif now >= freeze_until and probes_used < 2 and probe_budget > 0:
                            probes_used += 1
                            probe_budget -= 1
                            self._set_target_workers(
                                min(self.max_workers, self.target_workers + 1),
                                "probe_plus_one", gain=round(gain, 3))
                            freeze_until = now + 30.0
                        else:
                            self._trace("ramp_eval", gain=round(gain, 3),
                                        action="frozen")
                prev_window_thr = window_thr
                prev_window_workers = workers_at_window_start
                workers_at_window_start = self.target_workers
                last_eval_t = now
                last_eval_bytes = done_bytes

        # Shutdown workers.
        self.stop_event.set()
        for wid in list(self.active_conns):
            self._close_conn(wid)
        for thread in self.workers.values():
            thread.join(timeout=10)
        elapsed = self._now()
        self.persist()

        if self.error is not None:
            raise self.error

        done_bytes = self._bytes_done()
        result = {
            "elapsed_seconds": round(elapsed, 3),
            "total_bytes": self.total,
            "bytes_done": done_bytes,
            "paused": self.paused,
            "pause_fraction_actual": round(done_bytes / self.total, 4) if self.total else None,
            "throughput_mib_s": mib_s(self.total / elapsed) if not self.paused else None,
            "sha256": hashlib.sha256(bytes(self.buffer)).hexdigest() if not self.paused else None,
            "final_path": self.final_path,
            "restart_reason": self.restart_reason,
            "target_workers_final": self.target_workers,
            "ceiling_final": self.ceiling,
            "domain_caps": {k: {"cap": v["cap"], "ttl_seconds": v["ttl_seconds"]}
                            for k, v in self.domain_caps.items()},
            "collapse_events": collapse_events,
            "splits": self.splits,
            "split_events": self.split_events,
            "retries": self.retries_total,
            "trace": self.trace,
            "speed_samples": self.speed_samples,
            "timeline": self.timeline,
            "segments": [{"start": s.start, "end": s.end, "written": s.written,
                          "discarded_tail": s.discarded_tail,
                          "was_active": s.was_active}
                         for s in self.segments],
        }
        return result


# --- Tests ----------------------------------------------------------------

def run_test(name, fn, port):
    log(f"\n=== TEST {name} ===")
    started = time.monotonic()
    try:
        result = fn(port)
        result["passed"] = all(result.get("assertions", {}).values()) \
            and result.get("error") is None
    except Exception as exc:  # record plainly, keep the suite going
        result = {"passed": False, "assertions": {},
                  "error": f"{type(exc).__name__}: {exc}"}
        log(f"  ERROR: {result['error']}")
    result["wall_seconds"] = round(time.monotonic() - started, 3)
    log(f"  -> {'PASS' if result['passed'] else 'FAIL'} "
        f"({result['wall_seconds']}s) assertions={result.get('assertions')}")
    return result


def test_throughput(port):
    expected_sha = STATE.set_payload(b"v1", THROUGHPUT_TOTAL, '"v1"')
    STATE.penalty_mode = False

    STATE.reset_log()
    r108 = download_108(port, "/final/file")
    STATE.wait_idle()
    max108 = max_sending_overlap(STATE.entries("GET"))
    log(f"  1.0.8: {r108['elapsed_seconds']}s  {r108['throughput_mib_s']} MiB/s  "
        f"max_concurrent_sending={max108}  sha_ok={r108['sha256'] == expected_sha}")

    STATE.reset_log()
    engine = Engine109(port, "/final/file",
                       persist_map_path=OUT_DIR / "throughput_segment_map_109.json",
                       state=STATE)
    r109 = engine.download()
    STATE.wait_idle()
    max109 = max_sending_overlap(STATE.entries("GET"))
    worker_levels = sorted({e["workers"] for e in r109["trace"]})
    ramp_actions = [(e["t"], e["event"], e.get("to_workers"))
                    for e in r109["trace"] if "to_workers" in e]
    ratio = (r108["elapsed_seconds"] / r109["elapsed_seconds"]
             if r109["elapsed_seconds"] else 0)
    log(f"  1.0.9: {r109['elapsed_seconds']}s  {r109['throughput_mib_s']} MiB/s  "
        f"max_concurrent_sending={max109}  sha_ok={r109['sha256'] == expected_sha}")
    log(f"  speedup: {ratio:.2f}x   worker levels seen: {worker_levels}")
    log(f"  ramp trace: {ramp_actions}")
    log(f"  splits: {r109['splits']}  retries: {r109['retries']}")

    return {
        "total_bytes": THROUGHPUT_TOTAL,
        "engine_108": {**r108, "max_concurrent_sending": max108,
                       "sha256_match": r108["sha256"] == expected_sha},
        "engine_109": {**r109, "max_concurrent_sending": max109,
                       "sha256_match": r109["sha256"] == expected_sha},
        "speedup_ratio": round(ratio, 3),
        "worker_levels_seen": worker_levels,
        "assertions": {
            "109_at_least_6x_faster": ratio >= 6.0,
            "ramp_reached_32_workers": 32 in worker_levels,
            "ramp_trace_4_8_16_32": all(w in worker_levels for w in (4, 8, 16, 32)),
            "108_single_effective_connection": max108 == 1,
            "109_many_real_connections": max109 >= 24,
            "both_hashes_match": r108["sha256"] == expected_sha
                                 and r109["sha256"] == expected_sha,
        },
    }


def test_penalty(port):
    expected_sha = STATE.set_payload(b"v1", PENALTY_TOTAL, '"v1"')
    STATE.penalty_mode = True
    optimum_bps = PENALTY_THRESHOLD * THROTTLE_BPS
    try:
        STATE.reset_log()
        engine = Engine109(port, "/final/file",
                           persist_map_path=OUT_DIR / "penalty_segment_map_109.json",
                           state=STATE)
        r = engine.download()
        STATE.wait_idle()
    finally:
        STATE.penalty_mode = False

    collapses = r["collapse_events"]
    post_thr = None
    steady_thr = None
    if collapses:
        c = collapses[0]
        post_bytes = r["total_bytes"] - c["bytes_done"]
        post_time = r["elapsed_seconds"] - c["t"]
        post_thr = post_bytes / post_time if post_time > 0 else 0
        # Steady-state finish throughput: bytes moved in the window
        # [rollback+1s, rollback+3s] (after retired connections drain,
        # before the final tail), from the 0.5 s timeline samples.
        # This is the "not stuck collapsed" measure; the post-rollback
        # overall average additionally includes the tail drain.
        def bytes_at(t):
            samples = r["timeline"]
            return min(samples, key=lambda s: abs(s["t"] - t))["bytes_done"]
        steady_thr = (bytes_at(c["t"] + 3.0) - bytes_at(c["t"] + 1.0)) / 2.0
    overall_bps = r["total_bytes"] / r["elapsed_seconds"]
    max_overlap = max_sending_overlap(STATE.entries("GET"))
    log(f"  elapsed={r['elapsed_seconds']}s overall={mib_s(overall_bps)} MiB/s "
        f"max_concurrent_sending={max_overlap}")
    log(f"  collapse events: {collapses}")
    log(f"  post-rollback overall: {mib_s(post_thr) if post_thr else None} MiB/s "
        f"(ratio {round(post_thr / optimum_bps, 3) if post_thr else None}); "
        f"steady window [rb+1s, rb+3s]: {mib_s(steady_thr) if steady_thr else None} MiB/s "
        f"(8-conn optimum {mib_s(optimum_bps)} MiB/s, "
        f"ratio {round(steady_thr / optimum_bps, 3) if steady_thr else None})")
    log(f"  domain caps: {r['domain_caps']}  final workers={r['target_workers_final']}")

    return {
        "total_bytes": PENALTY_TOTAL,
        "engine_109": {**r, "max_concurrent_sending": max_overlap,
                       "sha256_match": r["sha256"] == expected_sha},
        "optimum_8conn_mib_s": mib_s(optimum_bps),
        "overall_mib_s": mib_s(overall_bps),
        "overall_ratio_vs_optimum": round(overall_bps / optimum_bps, 3),
        "post_rollback_mib_s": mib_s(post_thr) if post_thr else None,
        "post_rollback_ratio_vs_optimum": round(post_thr / optimum_bps, 3) if post_thr else None,
        "steady_post_rollback_mib_s": mib_s(steady_thr) if steady_thr else None,
        "steady_ratio_vs_optimum": round(steady_thr / optimum_bps, 3) if steady_thr else None,
        "steady_window_definition": "bytes in [rollback+1s, rollback+3s] / 2s, from 0.5s timeline samples",
        "assertions": {
            "probed_into_penalty_zone": max_overlap > PENALTY_THRESHOLD,
            "collapse_detected_gain_below_0_5": bool(collapses)
                and all(c["gain"] < 0.5 for c in collapses),
            "rolled_back_to_8": bool(collapses)
                and collapses[0]["to_workers"] == PENALTY_THRESHOLD,
            "domain_cap_8_learned": r["domain_caps"].get("127.0.0.1", {}).get("cap")
                == PENALTY_THRESHOLD,
            "finish_throughput_at_least_0_7x_optimum": steady_thr is not None
                and steady_thr >= 0.7 * optimum_bps,
            "post_rollback_overall_at_least_0_5x_optimum": post_thr is not None
                and post_thr >= 0.5 * optimum_bps,
            "final_workers_at_cap": r["target_workers_final"] == PENALTY_THRESHOLD,
            "hash_match": r["sha256"] == expected_sha,
        },
    }


def _pause_run(port, total, map_name):
    map_path = OUT_DIR / map_name
    engine = Engine109(port, "/final/file", persist_map_path=map_path,
                       pause_at_fraction=0.30, state=STATE)
    result = engine.download()
    STATE.wait_idle()
    assert result["paused"], "engine did not pause"
    return map_path, result


def test_resume(port):
    expected_sha = STATE.set_payload(b"v1", RESUME_TOTAL, '"v1"')
    STATE.penalty_mode = False
    STATE.reset_log()
    map_path, paused = _pause_run(port, RESUME_TOTAL, "resume_segment_map_109.json")
    phase1_entries = STATE.entries("GET")

    saved = json.loads(map_path.read_text())
    fsynced = [(s["start"], s["start"] + s["written"] - 1)
               for s in saved["segments"] if s["written"] > 0]
    fsynced_bytes = intervals_bytes(fsynced)
    missing = complement(fsynced, RESUME_TOTAL)
    missing_bytes = intervals_bytes(missing)
    pause_segments = paused["segments"]
    active_at_pause = [s for s in pause_segments if s["was_active"]
                       and s["written"] < s["end"] - s["start"] + 1]
    max_tail = max((s["discarded_tail"] for s in pause_segments), default=0)
    log(f"  paused at {paused['pause_fraction_actual']:.1%} "
        f"fsynced={fsynced_bytes} missing={missing_bytes} "
        f"active_segments={len(active_at_pause)} max_unfsynced_tail={max_tail}B")

    STATE.reset_log()
    engine = Engine109(port, "/final/file", persist_map_path=map_path, state=STATE)
    resumed = engine.download(resume=True)
    STATE.wait_idle()
    phase2 = [e for e in STATE.entries("GET") if e["status"] == 206]
    phase2_intervals = [(e["req_start"], e["req_end"]) for e in phase2]
    phase2_union = merge_intervals(phase2_intervals)
    phase2_server_bytes = STATE.body_bytes()

    # First resumed request per paused segment must start exactly at
    # that segment's persisted fsynced offset.
    first_start_ok = True
    for s in saved["segments"]:
        if s["written"] >= s["end"] - s["start"] + 1:
            starts = [a for a, _ in phase2_intervals if s["start"] <= a <= s["end"]]
            if starts:
                first_start_ok = False  # completed segment re-requested
            continue
        starts = [a for a, _ in phase2_intervals if s["start"] <= a <= s["end"]]
        if not starts or min(starts) != s["start"] + s["written"]:
            first_start_ok = False

    disjoint = intervals_disjoint(phase2_intervals, fsynced)
    union_ok = phase2_union == merge_intervals(missing)
    tails_ok = all(s["discarded_tail"] < CLIENT_CHUNK for s in pause_segments)
    log(f"  resume: requests={len(phase2)} union_bytes={intervals_bytes(phase2_intervals)} "
        f"server_bytes={phase2_server_bytes} disjoint_from_fsynced={disjoint} "
        f"union_equals_missing={union_ok} first_start_exact={first_start_ok}")
    log(f"  final sha ok={resumed['sha256'] == expected_sha}")

    return {
        "total_bytes": RESUME_TOTAL,
        "pause_fraction_actual": paused["pause_fraction_actual"],
        "fsynced_bytes_at_pause": fsynced_bytes,
        "missing_bytes_at_pause": missing_bytes,
        "segment_map_path": str(map_path),
        "segment_map": saved,
        "phase1_requests": len(phase1_entries),
        "active_segments_at_pause": len(active_at_pause),
        "max_unfsynced_tail_bytes": max_tail,
        "client_chunk_bytes": CLIENT_CHUNK,
        "phase2_requests": [{"range": e["range"], "bytes_sent": e["bytes_sent"]}
                            for e in phase2],
        "phase2_requested_union_bytes": intervals_bytes(phase2_intervals),
        "phase2_server_bytes_sent": phase2_server_bytes,
        "phase2_split_waste_bytes": phase2_server_bytes - intervals_bytes(phase2_intervals),
        "resume_elapsed_seconds": resumed["elapsed_seconds"],
        "sha256_match": resumed["sha256"] == expected_sha,
        "assertions": {
            "paused_near_30_percent": 0.25 <= paused["pause_fraction_actual"] <= 0.45,
            "no_fsynced_byte_rerequested": disjoint,
            "resumed_union_equals_missing_exactly": union_ok,
            "first_resume_start_equals_fsynced_offset": first_start_ok,
            "unfsynced_tail_below_one_chunk_per_segment": tails_ok,
            "final_hash_match": resumed["sha256"] == expected_sha,
            "no_restart_on_resume": resumed["restart_reason"] is None,
        },
    }


def test_etag_flip(port):
    old_sha = STATE.set_payload(b"v1", ETAG_TOTAL, '"v1"')
    STATE.penalty_mode = False
    STATE.reset_log()
    map_path, paused = _pause_run(port, ETAG_TOTAL, "etag_segment_map_109.json")

    # Server file changes under the paused job: new content + new ETag.
    new_sha = STATE.set_payload(b"v2", ETAG_TOTAL, '"v2"')
    STATE.reset_log()
    engine = Engine109(port, "/final/file", persist_map_path=map_path, state=STATE)
    resumed = engine.download(resume=True)
    STATE.wait_idle()
    phase2 = [e for e in STATE.entries("GET") if e["status"] == 206]
    phase2_intervals = [(e["req_start"], e["req_end"]) for e in phase2]
    union = merge_intervals(phase2_intervals)
    log(f"  restart_reason={resumed['restart_reason']} "
        f"phase2_union={union} server_bytes={STATE.body_bytes()}")
    log(f"  hash==new: {resumed['sha256'] == new_sha}  hash==old: {resumed['sha256'] == old_sha}")

    return {
        "total_bytes": ETAG_TOTAL,
        "pause_fraction_actual": paused["pause_fraction_actual"],
        "restart_reason": resumed["restart_reason"],
        "phase2_requested_union": union,
        "phase2_server_bytes_sent": STATE.body_bytes(),
        "sha256_matches_new_content": resumed["sha256"] == new_sha,
        "sha256_matches_old_content": resumed["sha256"] == old_sha,
        "assertions": {
            "etag_mismatch_detected": resumed["restart_reason"] == "etag_mismatch",
            "full_redownload_union": union == [(0, ETAG_TOTAL - 1)],
            "final_hash_is_new_content": resumed["sha256"] == new_sha,
            "no_splice_old_hash_absent": resumed["sha256"] != old_sha,
        },
    }


def test_redirect(port):
    expected_sha = STATE.set_payload(b"v1", REDIRECT_TOTAL, '"v1"')
    STATE.penalty_mode = False
    STATE.reset_log()
    engine = Engine109(port, "/redirect/file",
                       persist_map_path=OUT_DIR / "redirect_segment_map_109.json",
                       state=STATE)
    r = engine.download()
    STATE.wait_idle()
    entries = STATE.entries()
    served_206 = [e for e in entries if e["status"] == 206]
    redirect_entries = [e for e in entries if e["path"] == "/redirect/file"]
    log(f"  final_path={r['final_path']} 206s={len(served_206)} "
        f"redirect_hits={len(redirect_entries)} sha_ok={r['sha256'] == expected_sha}")
    return {
        "total_bytes": REDIRECT_TOTAL,
        "final_path": r["final_path"],
        "elapsed_seconds": r["elapsed_seconds"],
        "served_206_paths": sorted({e["path"] for e in served_206}),
        "redirect_statuses": sorted({e["status"] for e in redirect_entries}),
        "sha256_match": r["sha256"] == expected_sha,
        "assertions": {
            "hash_match": r["sha256"] == expected_sha,
            "resolved_to_final": r["final_path"] == "/final/file",
            "range_served_only_on_final": bool(served_206)
                and all(e["path"] == "/final/file" for e in served_206),
            "redirect_endpoint_only_302": bool(redirect_entries)
                and all(e["status"] == 302 for e in redirect_entries),
        },
    }


def test_not_found(port):
    STATE.set_payload(b"v1", MIB, '"v1"')
    STATE.reset_log()
    engine = Engine109(port, "/missing", state=STATE)
    started = time.monotonic()
    status = None
    try:
        engine.download()
    except HttpError as exc:
        status = exc.status
    elapsed = time.monotonic() - started
    log(f"  404 surfaced: status={status} in {elapsed:.3f}s")
    return {
        "http_status": status,
        "elapsed_seconds": round(elapsed, 3),
        "assertions": {
            "http_404_raised": status == 404,
            "surfaced_within_5s": elapsed < 5.0,
        },
    }


# --- Main -----------------------------------------------------------------

def main():
    OUT_DIR.mkdir(exist_ok=True)
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.daemon_threads = True
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    log(f"Range server on 127.0.0.1:{port}  throttle={THROTTLE_BPS} B/s/conn  "
        f"penalty: >{PENALTY_THRESHOLD} conns -> {PENALTY_BPS} B/s/conn")

    started = time.monotonic()
    results = {"config": {
        "throttle_bytes_per_sec_per_connection": THROTTLE_BPS,
        "penalty_bytes_per_sec_per_connection": PENALTY_BPS,
        "penalty_threshold_connections": PENALTY_THRESHOLD,
        "request_latency_seconds": REQUEST_LATENCY,
        "client_chunk_fsync_bytes": CLIENT_CHUNK,
        "eval_window_seconds": 2.0,
        "ramp_start_workers": 4,
        "max_workers": 32,
        "totals": {"throughput": THROUGHPUT_TOTAL, "penalty": PENALTY_TOTAL,
                   "resume": RESUME_TOTAL, "etag_flip": ETAG_TOTAL,
                   "redirect": REDIRECT_TOTAL},
    }, "tests": {}}
    try:
        results["tests"]["throughput"] = run_test("1 throughput 1.0.8 vs 1.0.9",
                                                  test_throughput, port)
        results["tests"]["penalty"] = run_test("2 penalty rollback",
                                               test_penalty, port)
        results["tests"]["resume"] = run_test("3 resume byte-exactness",
                                              test_resume, port)
        results["tests"]["etag_flip"] = run_test("4 ETag flip clean restart",
                                                 test_etag_flip, port)
        results["tests"]["redirect"] = run_test("5 redirect chain",
                                                test_redirect, port)
        results["tests"]["not_found"] = run_test("6 HTTP 404 surfaces fast",
                                                 test_not_found, port)
    finally:
        server.shutdown()

    passed = [k for k, v in results["tests"].items() if v["passed"]]
    failed = [k for k, v in results["tests"].items() if not v["passed"]]
    results["summary"] = {
        "passed": passed, "failed": failed,
        "total_seconds": round(time.monotonic() - started, 3),
    }
    log(f"\n=== SUMMARY: {len(passed)}/6 passed, failed={failed} "
        f"total={results['summary']['total_seconds']}s ===")
    t = results["tests"].get("throughput", {})
    if "speedup_ratio" in t:
        log(f"throughput: 1.0.8 {t['engine_108']['throughput_mib_s']} MiB/s vs "
            f"1.0.9 {t['engine_109']['throughput_mib_s']} MiB/s "
            f"({t['speedup_ratio']}x), ramp levels {t['worker_levels_seen']}")
    p = results["tests"].get("penalty", {})
    if "post_rollback_mib_s" in p:
        log(f"penalty: post-rollback {p['post_rollback_mib_s']} MiB/s vs optimum "
            f"{p['optimum_8conn_mib_s']} MiB/s (ratio {p['post_rollback_ratio_vs_optimum']}), "
            f"overall {p['overall_mib_s']} MiB/s (ratio {p['overall_ratio_vs_optimum']})")

    # Keep segment-map JSONs as evidence; drop bulky .part binaries.
    for part in OUT_DIR.glob("*_segment_map_109.json.part"):
        part.unlink()
    json_path = OUT_DIR / "engine_109_test.json"
    json_path.write_text(json.dumps(results, indent=2, default=str))
    log_path = OUT_DIR / "engine_109_test.log"
    log(f"JSON written to {json_path}")
    log(f"Log written to {log_path}")
    log_path.write_text("\n".join(LOG_LINES) + "\n")
    return 0 if not failed else 1


if __name__ == "__main__":
    raise SystemExit(main())
