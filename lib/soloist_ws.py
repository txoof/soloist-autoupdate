"""Minimal stdlib-only WebSocket client for soloist's local API (RFC 6455, ws:// only).

Read-only by design for the now-playing tool: it only ever sends get_state.
"""
import base64
import json
import os
import socket
import struct
import time

MAX_MESSAGE = 4 * 1024 * 1024  # refuse frames/messages larger than 4 MiB
DEFAULT_ADDR = "127.0.0.1:9878"
SIZE_ORDER = ("xlarge", "large", "default", "small")


class WSError(Exception):
    pass


class ConnectionClosed(WSError, EOFError):
    pass


class NoState(WSError):
    """Connected, but no playback_state arrived in time."""


def parse_addr(addr):
    addr = (addr or DEFAULT_ADDR).strip()
    if addr.startswith("["):
        host, _, rest = addr[1:].partition("]")
        port = rest.lstrip(":")
    else:
        host, _, port = addr.rpartition(":")
        if not host:
            host, port = addr, ""
    try:
        return host or "127.0.0.1", int(port) if port else 9878
    except ValueError:
        raise WSError("bad address: %r" % addr)


_WS = " \t\n\r\v\f"


def read_conf(path, key, default=None):
    """Read KEY from a KEY=value config file without executing it.

    Same rules as conf_get in lib/soloist-common.sh (keep them in step):
    leading whitespace on a line is ignored; blank lines and lines starting
    with '#' are skipped; the line must start with exactly "KEY=" (no spaces
    around '='); the last assignment wins; the value is trimmed, then
    unquoted (single quotes literal, backslash outside quotes escapes the
    next character; no '#' comments inside a value, no double quotes); an
    empty value counts as missing and gives the default.
    """
    try:
        with open(path, encoding="utf-8", errors="replace", newline="\n") as fh:
            text = fh.read()
    except OSError:
        return default
    raw = None
    for line in text.split("\n"):
        if line.endswith("\r"):
            line = line[:-1]
        line = line.lstrip(_WS)
        if not line or line.startswith("#"):
            continue
        if line.startswith(key + "="):
            raw = line[len(key) + 1:]
    if raw is None:
        return default
    val = _unquote(raw.strip(_WS))
    return val if val else default


def _unquote(v):
    out, i, quoted = [], 0, False
    while i < len(v):
        c = v[i]
        if quoted:
            if c == "'":
                quoted = False
            else:
                out.append(c)
        elif c == "'":
            quoted = True
        elif c == "\\":
            i += 1
            out.append(v[i:i + 1])
        else:
            out.append(c)
        i += 1
    return "".join(out)


class Client:
    def __init__(self, sock):
        self.sock = sock
        self._buf = b""

    # -- low level -------------------------------------------------------
    def _read(self, n):
        while len(self._buf) < n:
            chunk = self.sock.recv(max(4096, n - len(self._buf)))
            if not chunk:
                raise ConnectionClosed("connection closed")
            self._buf += chunk
        out, self._buf = self._buf[:n], self._buf[n:]
        return out

    def _send_frame(self, opcode, payload=b""):
        n = len(payload)
        mask = os.urandom(4)
        hdr = bytearray([0x80 | opcode])
        if n < 126:
            hdr.append(0x80 | n)
        elif n < 65536:
            hdr += bytes([0x80 | 126]) + struct.pack(">H", n)
        else:
            hdr += bytes([0x80 | 127]) + struct.pack(">Q", n)
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
        self.sock.sendall(bytes(hdr) + mask + masked)

    def _read_message(self):
        """Return the next complete text message (str). Handles control frames."""
        parts, total, first_op = [], 0, None
        while True:
            b0, b1 = self._read(2)
            fin, op = b0 & 0x80, b0 & 0x0F
            n = b1 & 0x7F
            if n == 126:
                n = struct.unpack(">H", self._read(2))[0]
            elif n == 127:
                n = struct.unpack(">Q", self._read(8))[0]
            if n > MAX_MESSAGE or total + n > MAX_MESSAGE:
                raise WSError("frame too large")
            mask = self._read(4) if b1 & 0x80 else None
            data = self._read(n) if n else b""
            if mask:
                data = bytes(x ^ mask[i % 4] for i, x in enumerate(data))
            if op >= 0x8:  # control frames (never fragmented)
                if op == 0x8:
                    try:
                        self._send_frame(0x8, data[:2])
                    except OSError:
                        pass
                    raise ConnectionClosed("closed by server")
                if op == 0x9:
                    self._send_frame(0xA, data[:125])
                continue
            if op != 0:
                first_op = op
                parts = []
            elif first_op is None:
                raise WSError("unexpected continuation frame")
            parts.append(data)
            total += n
            if fin:
                op, first_op = first_op, None
                if op == 0x1:
                    return b"".join(parts).decode("utf-8", "replace")
                parts, total = [], 0  # binary: ignore

    # -- public ----------------------------------------------------------
    def command(self, name, **args):
        msg = {"type": "command", "command": name}
        msg.update(args)
        self._send_frame(0x1, json.dumps(msg).encode())

    def events(self):
        """Yield decoded JSON objects (dicts) forever; unparseable messages are skipped.

        Raises ConnectionClosed, or TimeoutError if the socket times out.
        """
        while True:
            try:
                m = json.loads(self._read_message())
            except ValueError:
                continue
            if isinstance(m, dict):
                yield m

    def get_state(self, timeout=5.0):
        """Send get_state; return the playback_state dict. Raises NoState on timeout."""
        deadline = time.monotonic() + timeout
        self.command("get_state")
        try:
            while True:
                left = deadline - time.monotonic()
                if left <= 0:
                    raise NoState("no playback_state received")
                self.sock.settimeout(left)
                msg = next(self.events())
                if msg.get("type") == "playback_state":
                    return msg
        except (TimeoutError, socket.timeout):
            raise NoState("no playback_state received")

    def close(self):
        try:
            self._send_frame(0x8, struct.pack(">H", 1000))
        except OSError:
            pass
        try:
            self.sock.close()
        except OSError:
            pass


def connect(addr=DEFAULT_ADDR, timeout=5.0):
    host, port = parse_addr(addr)
    sock = socket.create_connection((host, port), timeout=timeout)
    try:
        key = base64.b64encode(os.urandom(16)).decode()
        sock.sendall(
            ("GET / HTTP/1.1\r\nHost: %s:%d\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
             "Sec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n\r\n" % (host, port, key)).encode())
        resp, deadline = b"", time.monotonic() + timeout
        while b"\r\n\r\n" not in resp:
            if len(resp) > 16384 or time.monotonic() > deadline:
                raise WSError("bad handshake")
            c = sock.recv(1)
            if not c:
                raise WSError("handshake: connection closed")
            resp += c
        if b" 101 " not in resp.split(b"\r\n")[0] + b" ":
            raise WSError("handshake refused: %r" % resp.split(b"\r\n")[0][:80])
    except BaseException:
        sock.close()
        raise
    return Client(sock)


def _g(d, *path):
    for p in path:
        if isinstance(d, dict):
            d = d.get(p)
        elif isinstance(d, list) and isinstance(p, int) and 0 <= p < len(d):
            d = d[p]
        else:
            return None
    return d


def _int(v):
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def flatten(state, now_ms=None):
    """Turn a playback_state message into the flat now-playing dict. Missing -> None."""
    if not isinstance(state, dict):
        state = {}
    dec = _g(state, "item", "decorations")
    dec = dec if isinstance(dec, dict) else {}
    creators = dec.get("creators")
    artists = []
    for c in creators if isinstance(creators, list) else []:
        name = _g(c, "entity", "decorations", "identity", "name")
        if isinstance(name, str):
            artists.append(name)
    art = {"small": None, "default": None, "large": None, "xlarge": None}
    covers = _g(dec, "visual_identity", "cover")
    last = None
    for c in covers if isinstance(covers, list) else []:
        if isinstance(c, dict) and isinstance(c.get("url"), str):
            last = c["url"]
            if c.get("size") in art:
                art[c["size"]] = c["url"]
    url = next((art[s] for s in SIZE_ORDER if art[s]), last)
    pos = _int(_g(state, "position", "position_ms"))
    status = state.get("status")
    dur = _int(_g(dec, "playback", "duration_ms"))
    ts, speed = _int(_g(state, "position", "timestamp_ms")), _int(_g(state, "position", "speed"))
    if pos is not None and status == "playing" and ts and speed:
        # position was measured at ts; advance it to now
        now = now_ms if now_ms is not None else time.time() * 1000
        if 0 <= now - ts < 86400000:
            pos = pos + (now - ts) * speed
            if dur is not None:
                pos = min(pos, dur)
    return {
        "status": status if isinstance(status, str) else None,
        "track": _g(dec, "identity", "name"),
        "artists": artists,
        "album": _g(dec, "parent", "entity", "decorations", "identity", "name"),
        "artwork_url": url,
        "artwork": art,
        "duration_ms": dur,
        "position_ms": int(pos) if pos is not None else None,
        "volume": _int(state.get("volume")),
        "uri": _g(state, "item", "uri"),
    }
