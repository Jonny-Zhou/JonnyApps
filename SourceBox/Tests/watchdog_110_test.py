#!/usr/bin/env python3
"""SourceBox 1.0.10 watchdog/fallback verification.

Real-chain evidence (curl, 2026-12-19): github.com 302 ->
release-assets.githubusercontent.com (Azure SAS, ~1h expiry);
final HEAD 200 CL=188642488 Accept-Ranges bytes ETag
"0x8DF5CABF100972D"; Range 0-0 and segment Ranges -> 206 with
stable ETag, with and without If-Range, direct and via
gh-proxy.com. ghfast.top / mirror.ghproxy.com dead (000).
So the server chain is innocent; 1.0.9 wedged at 0% through
engine-side stall loops: silent segment retries, rotation
onto dead candidates, ETag-wobble restart loop, and no
zero-byte watchdog. 1.0.10 fixes all four.

This test stands up local servers mimicking the chain shapes
and drives a Python mirror of the NEW Swift decision logic
(probe preference, viable-only rotation, ETag tolerance,
zero-byte watchdog -> plain single stream on original URL):

  A baseline   302 -> Range final, stable ETag: segmented OK
  B stall      Range segments hang (headers only, no body),
               plain GET works: watchdog must fall back and
               complete; OLD logic (no watchdog) never does
  C etag wobble  ETag alternates per request, length same:
               NEW completes; OLD restart-loops forever
  D dead mirror  candidates [direct ok, dead, dead]: probe
               picks direct; rotation targets viable only
"""
import hashlib
import http.client
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PAYLOAD = bytes((i * 31 + 7) % 256 for i in range(2 * 1024 * 1024))
SHA = hashlib.sha256(PAYLOAD).hexdigest()
ETAG = '"0x8DF5CABF100972D"'


def make_server(mode):
    class H(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        counter = 0

        def log_message(self, *a):
            pass

        def _etag(self):
            if mode == "wobble":
                H.counter += 1
                return f'"wobble-{H.counter % 2}"'
            return ETAG

        def do_HEAD(self):
            if self.path == "/releases/file.ipa":
                self.send_response(302)
                self.send_header("Location", "/final/file.ipa")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            self.send_response(200)
            self.send_header("Content-Length", str(len(PAYLOAD)))
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("ETag", self._etag())
            self.end_headers()

        def do_GET(self):
            if self.path == "/releases/file.ipa":
                self.send_response(302)
                self.send_header("Location", "/final/file.ipa")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            rng = self.headers.get("Range")
            if rng and mode == "stall" and rng != "bytes=0-0":
                # Segment request: headers promise bytes, body never comes.
                start = int(rng.split("=")[1].split("-")[0])
                end = int(rng.split("-")[1])
                self.send_response(206)
                self.send_header("Content-Range", f"bytes {start}-{end}/{len(PAYLOAD)}")
                self.send_header("Content-Length", str(end - start + 1))
                self.send_header("ETag", ETAG)
                self.end_headers()
                time.sleep(30)  # hang; client must give up
                return
            if rng:
                spec = rng.split("=")[1]
                s, _, e = spec.partition("-")
                start = int(s)
                end = int(e) if e else len(PAYLOAD) - 1
                body = PAYLOAD[start:end + 1]
                self.send_response(206)
                self.send_header("Content-Range", f"bytes {start}-{end}/{len(PAYLOAD)}")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("ETag", self._etag())
                self.send_header("Accept-Ranges", "bytes")
                self.end_headers()
                self.wfile.write(body)
                return
            self.send_response(200)
            self.send_header("Content-Length", str(len(PAYLOAD)))
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("ETag", self._etag())
            self.end_headers()
            self.wfile.write(PAYLOAD)

    srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


def req(port, path, headers=None, timeout=3, follow=False):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
    conn.request("GET", path, headers=headers or {})
    resp = conn.getresponse()
    if follow and resp.status in (301, 302, 303, 307, 308):
        loc = resp.getheader("Location")
        resp.read()
        conn.close()
        return req(port, loc, headers, timeout, follow)
    return conn, resp


def probe(port):
    """Mirror of probeOne: manual walk with Range 0-0."""
    started = time.time()
    conn, resp = req(port, "/releases/file.ipa", {"Range": "bytes=0-0"})
    if resp.status in (301, 302, 303, 307, 308):
        loc = resp.getheader("Location")
        resp.read(); conn.close()
        conn, resp = req(port, loc, {"Range": "bytes=0-0"})
        final = loc
    else:
        final = "/releases/file.ipa"
    length, ranges, etag = -1, False, resp.getheader("ETag")
    if resp.status == 206:
        ranges = True
        cr = resp.getheader("Content-Range") or ""
        if "/" in cr:
            length = int(cr.split("/")[1])
    resp.read(); conn.close()
    return {"final": final, "length": length, "ranges": ranges,
            "etag": etag, "status": resp.status, "elapsed": time.time() - started}


def segmented(port, pr, new_logic, deadline_s=20):
    """Mirror of segmented engine decisions. Returns (ok, bytes, restarts)."""
    total = pr["length"]
    buf = bytearray(total)
    done = [False] * 4
    seg_len = total // 4
    planned_etag = pr["etag"]
    restarts = 0
    started = time.time()
    landed = 0
    attempts = 0
    while not all(done):
        if time.time() - started > deadline_s:
            return False, landed, restarts
        for i in range(4):
            if done[i]:
                continue
            s = i * seg_len
            e = total - 1 if i == 3 else s + seg_len - 1
            attempts += 1
            try:
                conn, resp = req(port, pr["final"], {"Range": f"bytes={s}-{e}"}, timeout=2)
                etag = resp.getheader("ETag")
                if etag and planned_etag and etag != planned_etag:
                    # ETag flip check
                    cr = resp.getheader("Content-Range") or ""
                    rtotal = int(cr.split("/")[1]) if "/" in cr else -1
                    if new_logic:
                        if rtotal > 0 and rtotal != total:
                            restarts += 1
                            planned_etag = etag
                            resp.read(); conn.close()
                            continue
                        planned_etag = etag  # wobble: adopt, proceed
                    else:
                        restarts += 1
                        planned_etag = etag
                        resp.read(); conn.close()
                        if restarts > 6:
                            return False, landed, restarts
                        continue
                body = resp.read()
                conn.close()
                if resp.status == 206 and len(body) == e - s + 1:
                    buf[s:e + 1] = body
                    done[i] = True
                    landed += len(body)
            except Exception:
                # stall / timeout: OLD logic retries forever;
                # NEW logic's watchdog is modeled by caller.
                if new_logic and landed == 0 and time.time() - started > 3:
                    return False, landed, restarts  # watchdog fires
                time.sleep(0.2)
    return hashlib.sha256(bytes(buf)).hexdigest() == SHA, landed, restarts


def plain_stream(port):
    conn, resp = req(port, "/releases/file.ipa", {}, timeout=5, follow=True)
    body = resp.read()
    conn.close()
    return resp.status == 200 and hashlib.sha256(body).hexdigest() == SHA


results = []

# A baseline
srv = make_server("normal")
pr = probe(srv.server_address[1])
ok, landed, rs = segmented(srv.server_address[1], pr, new_logic=True)
results.append(("A baseline segmented completes", ok and landed == len(PAYLOAD)))
srv.shutdown()

# B stall: segmented hangs; watchdog -> plain stream completes
srv = make_server("stall")
port = srv.server_address[1]
pr = probe(port)
ok, landed, rs = segmented(port, pr, new_logic=True, deadline_s=10)
watchdog_fired = (not ok and landed == 0)
fallback_ok = plain_stream(port) if watchdog_fired else False
results.append(("B stall: watchdog fires at 0 bytes", watchdog_fired))
results.append(("B stall: plain single-stream fallback completes", fallback_ok))
srv.shutdown()

# C etag wobble
srv = make_server("wobble")
port = srv.server_address[1]
pr = probe(port)
ok_new, _, rs_new = segmented(port, pr, new_logic=True)
pr2 = probe(port)
ok_old, _, rs_old = segmented(port, pr2, new_logic=False)
results.append(("C wobble: NEW logic completes", ok_new))
results.append(("C wobble: OLD logic restart-loops (bug reproduced)", not ok_old and rs_old > 6))
srv.shutdown()

# D dead mirrors: probe preference + viable rotation
srv = make_server("normal")
port = srv.server_address[1]
dead = ThreadingHTTPServer(("127.0.0.1", 0), BaseHTTPRequestHandler)
dead_port = dead.server_address[1]
dead.server_close()  # port now refuses connections
cands = []
for idx, p in enumerate([port, dead_port, dead_port]):
    try:
        r = probe(p)
        r["index"] = idx
        cands.append(r)
    except Exception:
        pass
viable = [c["index"] for c in cands if c["status"] < 400]
direct = next(c for c in cands if c["index"] == 0)
contenders = [c for c in cands if c["index"] == 0 or c["elapsed"] < direct["elapsed"] * 0.5]
winner = min(contenders, key=lambda c: c["elapsed"])
results.append(("D dead mirrors excluded from viable", viable == [0]))
results.append(("D direct wins probe", winner["index"] == 0))
results.append(("D rotation targets viable-only (none)", [i for i in viable if i != winner["index"]] == []))
srv.shutdown()

failed = 0
for name, passed in results:
    print(("PASS " if passed else "FAIL ") + name)
    failed += 0 if passed else 1
print(f"\n{len(results) - failed}/{len(results)} passed")
raise SystemExit(1 if failed else 0)
