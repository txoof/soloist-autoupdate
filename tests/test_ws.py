"""Tests for lib/soloist_ws.py and bin/soloist-nowplaying using a fake RFC 6455 server (stdlib only)."""
import base64
import copy
import hashlib
import json
import os
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import warnings

warnings.simplefilter("ignore", ResourceWarning)
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "lib"))
import soloist_ws as ws  # noqa: E402

NOWPLAYING = os.path.join(ROOT, "bin", "soloist-nowplaying")
with open(os.path.join(ROOT, "tests", "fixtures", "playback_state.json")) as f:
    FIXTURE = json.load(f)
GUID = b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


def frame(op, payload=b"", fin=True):
    n = len(payload)
    h = bytes([(0x80 if fin else 0) | op])
    if n < 126:
        h += bytes([n])
    elif n < 65536:
        h += bytes([126]) + struct.pack(">H", n)
    else:
        h += bytes([127]) + struct.pack(">Q", n)
    return h + payload


class Conn:
    """Server side of one connection."""

    def __init__(self, sock, server):
        self.sock, self.server = sock, server

    def recv_exact(self, n):
        b = b""
        while len(b) < n:
            c = self.sock.recv(n - len(b))
            if not c:
                raise EOFError
            b += c
        return b

    def handshake(self):
        req = b""
        while b"\r\n\r\n" not in req:
            c = self.sock.recv(1)
            if not c:
                raise EOFError
            req += c
        key = [l.split(b":", 1)[1].strip() for l in req.split(b"\r\n") if l.lower().startswith(b"sec-websocket-key")][0]
        acc = base64.b64encode(hashlib.sha1(key + GUID).digest())
        self.sock.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                          b"Sec-WebSocket-Accept: " + acc + b"\r\n\r\n")

    def read_client_message(self):
        """Return the next client text message as a dict (client frames must be masked)."""
        while True:
            b0, b1 = self.recv_exact(2)
            assert b1 & 0x80, "client frame not masked"
            n = b1 & 0x7F
            if n == 126:
                n = struct.unpack(">H", self.recv_exact(2))[0]
            elif n == 127:
                n = struct.unpack(">Q", self.recv_exact(8))[0]
            mask = self.recv_exact(4)
            p = bytes(x ^ mask[i % 4] for i, x in enumerate(self.recv_exact(n)))
            op = b0 & 0xF
            if op == 0x8:
                raise EOFError
            if op == 0x1:
                msg = json.loads(p)
                self.server.received.append(msg)
                return msg

    def send_json(self, obj, **kw):
        self.sock.sendall(frame(0x1, json.dumps(obj).encode(), **kw))

    def send_raw(self, b):
        self.sock.sendall(b)


class FakeServer:
    def __init__(self, handler):
        self.handler, self.received, self.count = handler, [], 0
        self.lsock = socket.socket()
        self.lsock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.lsock.bind(("127.0.0.1", 0))
        self.lsock.listen(5)
        self.port = self.lsock.getsockname()[1]
        self.addr = "127.0.0.1:%d" % self.port
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def _run(self):
        while True:
            try:
                s, _ = self.lsock.accept()
            except OSError:
                return
            idx = self.count
            self.count += 1
            threading.Thread(target=self._serve, args=(s, idx), daemon=True).start()

    def _serve(self, s, idx):
        c = Conn(s, self)
        try:
            c.handshake()
            self.handler(c, idx)
        except (EOFError, OSError):
            pass
        finally:
            s.close()

    def stop(self):
        self.lsock.close()


def answer_state(state):
    def h(c, idx):
        c.send_json({"type": "auth_state", "logged_in": True})
        c.send_raw(frame(0x9, b"hi"))  # ping
        while True:
            m = c.read_client_message()
            if m.get("command") == "get_state":
                c.send_json({"type": "volume_changed", "volume": 50})  # unrelated event first
                c.send_json({"type": "somethingnew", "x": 1})
                c.send_json(state)
    return h


def run_np(args, env_extra=None, timeout=20):
    env = {"PATH": os.environ["PATH"], "HOME": tempfile.gettempdir()}
    env.update(env_extra or {})
    return subprocess.run([sys.executable, "-I", NOWPLAYING] + args, capture_output=True, text=True,
                          env=env, timeout=timeout)


class FlattenTests(unittest.TestCase):
    def test_fixture(self):
        f = ws.flatten(FIXTURE)
        self.assertEqual(f["status"], "paused")
        self.assertEqual(f["track"], "I NEED YOU")
        self.assertEqual(f["artists"], ["Jon Batiste"])
        self.assertEqual(f["album"], "WE ARE")
        self.assertEqual(f["duration_ms"], 157133)
        self.assertEqual(f["position_ms"], 20198)
        self.assertEqual(f["volume"], 100)
        self.assertEqual(f["uri"], "spotify:track:0RDUnNaGubiseI1W9T3YTf")
        self.assertEqual(f["artwork_url"], f["artwork"]["xlarge"])
        self.assertEqual(set(f["artwork"]), {"small", "default", "large", "xlarge"})
        self.assertEqual(list(f), ["status", "track", "artists", "album", "artwork_url", "artwork",
                                   "duration_ms", "position_ms", "volume", "uri"])

    def test_missing_fields(self):
        f = ws.flatten({"type": "playback_state"})
        self.assertIsNone(f["track"])
        self.assertEqual(f["artists"], [])
        self.assertIsNone(f["artwork_url"])
        self.assertIsNone(f["position_ms"])
        self.assertEqual(ws.flatten(None)["status"], None)
        weird = {"item": {"decorations": {"creators": [None, {"entity": 3}], "visual_identity": {"cover": "x"}}}}
        self.assertEqual(ws.flatten(weird)["artists"], [])

    def test_playing_position_advances(self):
        s = copy.deepcopy(FIXTURE)
        s["status"] = "playing"
        s["position"]["speed"] = 1
        ts = s["position"]["timestamp_ms"]
        self.assertEqual(ws.flatten(s, now_ms=ts + 3000)["position_ms"], 23198)
        self.assertEqual(ws.flatten(s, now_ms=ts + 10**7)["position_ms"], 157133)  # clamped

    def test_artwork_fallback(self):
        s = {"item": {"decorations": {"visual_identity": {"cover": [{"url": "u1"}, {"url": "u2", "size": "small"}]}}}}
        self.assertEqual(ws.flatten(s)["artwork_url"], "u2")


class ConfTests(unittest.TestCase):
    def test_read_conf(self):
        with tempfile.NamedTemporaryFile("w", suffix=".conf", delete=False) as t:
            t.write("# c\nA=1\nWS_ADDR='10.0.0.1:99'\nNAME='it'\\''s'\nCMD='$(touch /tmp/pwned)'\n")
        try:
            self.assertEqual(ws.read_conf(t.name, "WS_ADDR"), "10.0.0.1:99")
            self.assertEqual(ws.read_conf(t.name, "NAME"), "it's")
            self.assertEqual(ws.read_conf(t.name, "CMD"), "$(touch /tmp/pwned)")
            self.assertIsNone(ws.read_conf(t.name, "NOPE"))
            self.assertEqual(ws.read_conf("/nonexistent", "A", "d"), "d")
        finally:
            os.unlink(t.name)

    def test_tricky_conf_matches_expected(self):
        # Same fixture and expected values as tests/test_start.sh (conf_get in bash).
        here = os.path.dirname(os.path.abspath(__file__))
        conf = os.path.join(here, "fixtures", "tricky.conf")
        with open(os.path.join(here, "fixtures", "tricky.expected"), encoding="utf-8") as fh:
            rows = [l.rstrip("\n").split("\t", 1) for l in fh if l.strip("\n")]
        self.assertGreater(len(rows), 15)
        for key, want in rows:
            with self.subTest(key=key):
                self.assertEqual(ws.read_conf(conf, key, ""), want)
        self.assertEqual(ws.read_conf(conf, "EMPTY", "dflt"), "dflt")
        self.assertEqual(ws.read_conf(conf, "NOPE", "dflt"), "dflt")

    def test_parse_addr(self):
        self.assertEqual(ws.parse_addr("127.0.0.1:9878"), ("127.0.0.1", 9878))
        self.assertEqual(ws.parse_addr("[::1]:5"), ("::1", 5))


class ClientTests(unittest.TestCase):
    def connect(self, addr):
        c = ws.connect(addr)
        self.addCleanup(c.close)
        return c

    def test_get_state_with_ping_and_noise(self):
        srv = FakeServer(answer_state(FIXTURE))
        self.addCleanup(srv.stop)
        c = self.connect(srv.addr)
        st = c.get_state()
        self.assertEqual(st["status"], "paused")
        c.close()
        self.assertTrue(all(m == {"type": "command", "command": "get_state"} for m in srv.received))

    def test_fragmented_message(self):
        data = json.dumps(FIXTURE).encode()
        a, b, d = data[:100], data[100:300], data[300:]

        def h(c, idx):
            c.read_client_message()
            c.send_raw(frame(0x1, a, fin=False) + frame(0x9, b"p") + frame(0x0, b, fin=False) + frame(0x0, d))
            time.sleep(0.5)

        srv = FakeServer(h)
        self.addCleanup(srv.stop)
        self.assertEqual(self.connect(srv.addr).get_state()["volume"], 100)

    def test_large_frame_header_over_64k(self):
        big = copy.deepcopy(FIXTURE)
        big["pad"] = "x" * 100000
        srv = FakeServer(answer_state(big))
        self.addCleanup(srv.stop)
        self.assertEqual(self.connect(srv.addr).get_state()["status"], "paused")

    def test_close_frame(self):
        def h(c, idx):
            c.read_client_message()
            c.send_raw(frame(0x8, struct.pack(">H", 1000)))
            time.sleep(0.5)

        srv = FakeServer(h)
        self.addCleanup(srv.stop)
        c = self.connect(srv.addr)
        with self.assertRaises(ws.ConnectionClosed):
            c.get_state()

    def test_oversize_frame_rejected(self):
        def h(c, idx):
            c.read_client_message()
            c.send_raw(bytes([0x81, 127]) + struct.pack(">Q", 10 * 1024 * 1024))
            time.sleep(0.5)

        srv = FakeServer(h)
        self.addCleanup(srv.stop)
        with self.assertRaises(ws.WSError):
            self.connect(srv.addr).get_state()

    def test_bad_json_and_non_dict_skipped(self):
        def h(c, idx):
            c.read_client_message()
            c.send_raw(frame(0x1, b"not json") + frame(0x1, b"[1,2]") + frame(0x2, b"\x00\x01"))
            c.send_json(FIXTURE)
            time.sleep(0.5)

        srv = FakeServer(h)
        self.addCleanup(srv.stop)
        self.assertEqual(self.connect(srv.addr).get_state()["status"], "paused")

    def test_handshake_refused(self):
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        s.listen(1)

        def run():
            c, _ = s.accept()
            c.recv(4096)
            c.sendall(b"HTTP/1.1 400 Bad Request\r\n\r\n")
            c.close()

        threading.Thread(target=run, daemon=True).start()
        self.addCleanup(s.close)
        with self.assertRaises(ws.WSError):
            ws.connect("127.0.0.1:%d" % s.getsockname()[1])


class CliTests(unittest.TestCase):
    def test_default_json_and_status(self):
        srv = FakeServer(answer_state(FIXTURE))
        self.addCleanup(srv.stop)
        r = run_np(["--ws", srv.addr])
        self.assertEqual(r.returncode, 0, r.stderr)
        d = json.loads(r.stdout)
        self.assertEqual(d["track"], "I NEED YOU")
        self.assertEqual(d["artwork"]["small"][:8], "https://")
        r = run_np(["--status", "--ws", srv.addr])
        self.assertEqual((r.returncode, r.stdout), (0, "paused\n"))
        self.assertTrue(all(m.get("command") == "get_state" for m in srv.received))

    def test_ws_from_config(self):
        srv = FakeServer(answer_state(FIXTURE))
        self.addCleanup(srv.stop)
        with tempfile.TemporaryDirectory() as d:
            conf = os.path.join(d, "soloist.conf")
            with open(conf, "w") as f:
                f.write("API_KEY='a'\\''b'\nWS_ADDR='%s'\n" % srv.addr)
            r = run_np(["--status"], {"SOLOIST_CONF": conf})
        self.assertEqual((r.returncode, r.stdout), (0, "paused\n"))

    def test_cannot_connect_exit_3(self):
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
        s.close()
        r = run_np(["--ws", "127.0.0.1:%d" % port])
        self.assertEqual(r.returncode, 3)

    def test_no_state_exit_4(self):
        def h(c, idx):
            c.send_json({"type": "auth_state", "logged_in": False})
            time.sleep(8)

        srv = FakeServer(h)
        self.addCleanup(srv.stop)
        t0 = time.time()
        r = run_np(["--ws", srv.addr])
        self.assertEqual(r.returncode, 4, r.stderr)
        self.assertLess(time.time() - t0, 8)

    def test_usage_exit_2(self):
        self.assertEqual(run_np(["--bogus"]).returncode, 2)

    def test_follow(self):
        def variant(**kw):
            s = copy.deepcopy(FIXTURE)
            for k, v in kw.items():
                if k == "pos":
                    s["position"]["position_ms"] = v
                elif k == "status":
                    s["status"] = v
                elif k == "volume":
                    s["volume"] = v
            return s

        current = {"state": variant()}

        lock = threading.Lock()

        def push(c):
            # position-only change (no line expected), then volume change, then drop the link
            with lock:
                c.send_json({"type": "position_sync"})
            time.sleep(0.2)
            current["state"] = variant(pos=99000)
            with lock:
                c.send_json({"type": "playback_changed"})
            time.sleep(0.2)
            current["state"] = variant(pos=99500, volume=30)
            with lock:
                c.send_json({"type": "volume_changed"})
            time.sleep(0.4)
            c.sock.shutdown(socket.SHUT_RDWR)

        def h(c, idx):
            first = True
            while True:
                m = c.read_client_message()
                if m.get("command") == "get_state":
                    with lock:
                        c.send_json(current["state"])
                    if idx == 0 and first:
                        first = False
                        threading.Thread(target=push, args=(c,), daemon=True).start()

        srv = FakeServer(h)
        self.addCleanup(srv.stop)
        env = {"PATH": os.environ["PATH"], "HOME": tempfile.gettempdir()}
        p = subprocess.Popen([sys.executable, "-I", NOWPLAYING, "--follow", "--ws", srv.addr],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
        self.addCleanup(p.stderr.close)
        self.addCleanup(p.stdout.close)
        try:
            lines = []
            t = threading.Thread(target=lambda: [lines.append(l) for l in p.stdout], daemon=True)
            t.start()
            time.sleep(1.2)
            self.assertEqual(len(lines), 2, lines)  # initial + volume change; position-only ignored
            self.assertEqual(json.loads(lines[0])["volume"], 100)
            second = json.loads(lines[1])
            self.assertEqual(second["volume"], 30)
            self.assertEqual(second["position_ms"], 99500)  # position kept current
            self.assertNotIn("\n", lines[0].rstrip("\n"))
            # after the drop it reconnects (backoff 1 s); unchanged state prints nothing new
            current["state"] = variant(status="playing", volume=30)
            deadline = time.time() + 8
            while srv.count < 2 and time.time() < deadline:
                time.sleep(0.1)
            self.assertGreaterEqual(srv.count, 2, "did not reconnect")
            time.sleep(0.8)
            self.assertEqual(len(lines), 3, lines)
            self.assertEqual(json.loads(lines[2])["status"], "playing")
        finally:
            p.terminate()
            p.wait(5)
            t.join(5)
        self.assertTrue(all(m.get("command") == "get_state" for m in srv.received))


if __name__ == "__main__":
    unittest.main()
