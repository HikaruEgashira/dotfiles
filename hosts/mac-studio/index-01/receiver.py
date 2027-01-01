"""Index 01 v1 → oMLX → Versailles. Only an acknowledged delivery is complete."""

from contextlib import closing, contextmanager, suppress
from email.parser import BytesHeaderParser
from hashlib import sha256
from http.client import HTTPConnection, HTTPException
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from io import BytesIO
from pathlib import Path
import hmac
import json
import os
import re
import secrets
import socket
import sqlite3
import stat
import subprocess
import sys
import tempfile
import threading
import time
import wave


ADDRESS = ("127.0.0.1", 18401)
OMLX = ("127.0.0.1", 18372)
MAX_AUDIO = 8 * 1024 * 1024
MAX_BODY = MAX_AUDIO + 256 * 1024
MAX_PCM = 300 * 16000 * 2
MAX_REPLY = 128 * 1024
MAX_TEXT = 16384
MAX_JOBS = 2
MAX_CONNECTIONS = 6
RECEIPT_SECONDS = 30 * 24 * 60 * 60
READ_SECONDS = 15
DECODE_SECONDS = 15
OMLX_SECONDS = 45
IPC_SECONDS = 3


class Reject(Exception):
    def __init__(self, status, message=None):
        self.status = status
        self.message = message


def private_dir(path):
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        if os.fstat(fd).st_uid != os.geteuid():
            raise PermissionError
        os.fchmod(fd, 0o700)
    finally:
        os.close(fd)


@contextmanager
def private_file(path, flags):
    fd = os.open(path, flags | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or info.st_nlink != 1:
            raise PermissionError
        os.fchmod(fd, 0o600)
        yield fd
    finally:
        os.close(fd)


def load_secret(state):
    path = state / "signing-secret"
    if not path.exists():
        with tempfile.NamedTemporaryFile(dir=state) as tmp:
            tmp.write(secrets.token_hex(32).encode("ascii"))
            tmp.flush()
            os.fsync(tmp.fileno())
            with suppress(FileExistsError):
                os.link(tmp.name, path)
    with private_file(path, os.O_RDONLY) as fd:
        raw = os.read(fd, 1025)
    key = raw.decode("utf-8").strip().encode("utf-8")
    if len(raw) > 1024 or len(key) < 32:
        raise ValueError("Invalid signing key")
    return key


def header(headers, name):
    values = headers.get_all(name, [])
    if len(values) > 1:
        raise Reject(400)
    return values[0] if values else ""


def verify(headers, raw, key):
    version = header(headers, "X-Index-Webhook-Version")
    timestamp = header(headers, "X-Index-Timestamp")
    trigger = header(headers, "X-Index-Trigger")
    flag = header(headers, "X-Index-Test")
    signature = header(headers, "X-Index-Signature")
    if version != "1" or trigger not in ("single-click-hold", "double-click-hold", "test-event"):
        raise Reject(400)
    if flag not in ("", "true") or (flag == "true") != (trigger == "test-event"):
        raise Reject(400)
    if not re.fullmatch(r"[0-9]{1,12}", timestamp) or abs(int(time.time()) - int(timestamp)) > 300:
        raise Reject(401)
    # http.client maps the bytes of a header to Latin-1, while Pebble signs UTF-8.
    try:
        delivery = header(headers, "X-Index-Delivery").encode("latin-1")
        name = delivery.decode("utf-8")
    except UnicodeError:
        raise Reject(400) from None
    if not 1 <= len(delivery) <= 256 or not name.isprintable() or not name.strip():
        raise Reject(400)
    prefix = f"v{version}\n{timestamp}\n{name}\n{trigger}\n{1 if flag else 0}\n"
    mac = hmac.new(key, prefix.encode("utf-8"), sha256)
    mac.update(raw)
    if not re.fullmatch("[0-9a-f]{64}", signature) or not hmac.compare_digest(mac.hexdigest(), signature):
        raise Reject(401)
    return sha256(delivery).hexdigest(), bool(flag)


def recording(headers, raw, test):
    header(headers, "Content-Type")
    boundary = headers.get_boundary()
    if headers.get_content_type() != "multipart/form-data" or not boundary:
        raise Reject(415)
    if not re.fullmatch(r"[A-Za-z0-9'()+_,./:=?-]{1,70}", boundary):
        raise Reject(400)
    # Bind the unsigned Content-Type to the signed opening delimiter.
    delimiter = b"--" + boundary.encode("ascii")
    if not raw.startswith(delimiter + b"\r\n"):
        raise Reject(400)
    parts = raw[len(delimiter) + 2:].split(b"\r\n" + delimiter, 17)
    if len(parts) > 17 or parts.pop() not in (b"--", b"--\r\n"):
        raise Reject(400)
    fields = {}
    for i, part in enumerate(parts):
        if i and not part.startswith(b"\r\n"):
            raise Reject(400)
        data = part[2:] if i else part
        end = data.find(b"\r\n\r\n", 0, 4096)
        if end < 0:
            raise Reject(400)
        meta = BytesHeaderParser().parsebytes(data[:end] + b"\r\n\r\n")
        header(meta, "Content-Disposition")
        if meta.defects or meta.get_content_disposition() != "form-data":
            raise Reject(400)
        name = meta.get_param("name", header="Content-Disposition")
        if name in ("audio", "test", "client", "recordedAt"):
            if name in fields:
                raise Reject(400)
            if name == "audio":
                header(meta, "Content-Type")
                if meta.get_content_type() != "audio/mp4":
                    raise Reject(400)
            fields[name] = data[end + 4:]
    if fields.get("client") != b"ring" or not re.fullmatch(rb"[1-9][0-9]{12}", fields.get("recordedAt", b"")):
        raise Reject(400)
    audio = fields.get("audio")
    if test:
        if fields.get("test") != b"true" or audio is not None:
            raise Reject(400)
        return None
    if "test" in fields or not audio:
        raise Reject(422, "Audio required. Select Recording only.")
    if len(audio) > MAX_AUDIO:
        raise Reject(413)
    if header(headers, "X-Audio-Size") != str(len(audio)):
        raise Reject(400)
    return audio


def decode(audio, ffmpeg, state):
    # A trailing moov atom needs seeking. Anonymous files keep recordings out of the directory.
    with tempfile.TemporaryFile(dir=state) as src, tempfile.TemporaryFile(dir=state) as dst:
        src.write(audio)
        src.seek(0)
        args = [
            ffmpeg, "-nostdin", "-v", "error", "-xerror", "-max_alloc", "33554432",
            "-protocol_whitelist", "fd", "-f", "mov", "-codec_whitelist", "aac",
            "-enable_drefs", "0", "-use_absolute_path", "0",
            "-threads", "1", "-fd", str(src.fileno()), "-i", "fd:",
            "-map", "0:a:0", "-vn", "-sn", "-dn", "-map_metadata", "-1",
            "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", "-f", "s16le",
            "-fs", str(MAX_PCM + 1), "pipe:1",
        ]
        try:
            result = subprocess.run(
                args, stdin=subprocess.DEVNULL, stdout=dst, stderr=subprocess.DEVNULL,
                pass_fds=(src.fileno(),), timeout=DECODE_SECONDS, env={},
            )
        except subprocess.TimeoutExpired:
            raise Reject(503) from None
        dst.seek(0)
        pcm = dst.read(MAX_PCM + 1)
    if len(pcm) > MAX_PCM:
        raise Reject(413)
    if result.returncode or not pcm or len(pcm) % 2:
        raise Reject(422)
    # Whisper can emit confident text even for a silent recording.
    if not any(abs(sample) > 16 for sample in memoryview(pcm).cast("h")):
        raise Reject(422, "Silent recording.")
    out = BytesIO()
    with wave.open(out, "wb") as wav:
        wav.setparams((1, 2, 16000, 0, "NONE", ""))
        wav.writeframes(pcm)
    return out.getvalue()


@contextmanager
def deadline(sock, seconds):
    # A per-recv timeout alone lets a trickle of bytes hold a worker forever.
    def close_stream():
        with suppress(OSError):
            sock.shutdown(socket.SHUT_RDWR)

    timer = threading.Timer(seconds, close_stream)
    timer.daemon = True
    timer.start()
    try:
        yield timer
    finally:
        timer.cancel()


def transcribe(wav):
    boundary = secrets.token_hex(24)
    form = (
        f'--{boundary}\r\nContent-Disposition: form-data; name="model"\r\n\r\nwhisper-turbo\r\n'
        f'--{boundary}\r\nContent-Disposition: form-data; name="language"\r\n\r\nja\r\n'
        f'--{boundary}\r\nContent-Disposition: form-data; name="response_format"\r\n\r\njson\r\n'
        f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="index.wav"\r\n'
        'Content-Type: audio/wav\r\n\r\n'
    ).encode("ascii") + wav + f"\r\n--{boundary}--\r\n".encode("ascii")
    headers = {"Content-Type": f"multipart/form-data; boundary={boundary}"}
    start = time.monotonic()
    with closing(HTTPConnection(*OMLX, timeout=OMLX_SECONDS)) as conn:
        conn.connect()
        with deadline(conn.sock, OMLX_SECONDS - (time.monotonic() - start)):
            conn.request("POST", "/v1/audio/transcriptions", form, headers)
            with conn.getresponse() as response:
                if response.status != 200:
                    raise Reject(503)
                raw = response.read(MAX_REPLY + 1)
                if len(raw) > MAX_REPLY or response.length:
                    raise Reject(502)
    try:
        result = json.loads(raw.decode("utf-8"))
        text = result.get("text") if isinstance(result, dict) else None
        if not isinstance(text, str) or not text.strip():
            raise Reject(422)
        if len(text.encode("utf-8")) > MAX_TEXT:
            raise Reject(422)
    except (ValueError, RecursionError):
        raise Reject(502) from None
    return text.strip()


def deliver(path, digest, text):
    payload = json.dumps({"id": digest, "text": text}, ensure_ascii=False, separators=(",", ":"))
    info = path.lstat()
    if not stat.S_ISSOCK(info.st_mode) or info.st_uid != os.geteuid():
        raise Reject(503)
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(IPC_SECONDS)
        with deadline(sock, IPC_SECONDS):
            sock.connect(str(path))
            sock.sendall(payload.encode("utf-8") + b"\n")
            with sock.makefile("rb") as reader:
                reply = reader.readline(11)
    if reply == b"invalid\n":
        raise Reject(422)
    if reply not in (b"ok\n", b"duplicate\n"):
        raise Reject(503)


class Bridge:
    def __init__(self, state, ffmpeg):
        if not os.path.isabs(ffmpeg):
            raise ValueError("Expected absolute ffmpeg path")
        self.state = state
        self.ffmpeg = ffmpeg
        private_dir(state)
        self.key = load_secret(state)
        receipts = state / "accepted.sqlite3"
        with private_file(receipts, os.O_RDWR | os.O_CREAT):
            self.db = sqlite3.connect(receipts, timeout=2, check_same_thread=False)
        with self.db:
            self.db.execute("CREATE TABLE IF NOT EXISTS accepted (id TEXT PRIMARY KEY, received INTEGER NOT NULL) WITHOUT ROWID")
            self.db.execute("CREATE INDEX IF NOT EXISTS accepted_time ON accepted(received)")
            self.db.execute("DELETE FROM accepted WHERE received < ?", (int(time.time()) - RECEIPT_SECONDS,))
        self.pending = set()
        self.lock = threading.Lock()

    def receive(self, headers, raw):
        digest, test = verify(headers, raw, self.key)
        audio = recording(headers, raw, test)
        if test:
            return
        with self.lock:
            if self.db.execute("SELECT 1 FROM accepted WHERE id = ?", (digest,)).fetchone():
                return
            if digest in self.pending or len(self.pending) >= MAX_JOBS:
                raise Reject(503)
            self.pending.add(digest)
        try:
            wav = decode(audio, self.ffmpeg, self.state)
            text = transcribe(wav)
            deliver(self.state / "inbox.sock", digest, text)
            # A crash before the receipt is safe: Versailles also deduplicates by digest.
            now = int(time.time())
            with self.lock, self.db:
                self.db.execute("DELETE FROM accepted WHERE received < ?", (now - RECEIPT_SECONDS,))
                self.db.execute("INSERT INTO accepted VALUES (?, ?)", (digest, now))
        finally:
            with self.lock:
                self.pending.remove(digest)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def parse_request(self):
        if not super().parse_request():
            return False
        if "Tailscale-Funnel-Request" in self.headers:
            self.reply(403)
            return False
        return True

    def send_error(self, code, message=None, explain=None):
        self.reply(405 if code == 501 else code)

    def reply(self, status, message=None):
        self.close_connection = True
        self.send_response_only(status)
        self.send_header("Connection", "close")
        self.send_header("Cache-Control", "no-store")
        if status == 405:
            self.send_header("Allow", "POST")
        if status != 204:
            reason = message or {
                400: "Invalid Index 01 webhook v1 request.",
                401: "Check Sign requests, signing secret and phone clock.",
                403: "Funnel not accepted. Use the VPN.",
                405: "Index 01 の受信先に接続しました。Pebble アプリから署名付きのテストを送信できます。",
                413: "Recording too large or too long.",
                415: "Use multipart. Turn off Send as JSON.",
                422: "Unusable audio or transcript.",
                502: "Invalid transcription response. Retry later.",
                503: "Temporarily unavailable. Retry later.",
            }.get(status, "Request failed.")
            body = (reason + "\n").encode("utf-8")
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if status != 204 and getattr(self, "command", None) != "HEAD":
            self.wfile.write(body)

    def handle(self):
        with deadline(self.connection, READ_SECONDS) as timer:
            self.read_timer = timer
            super().handle()

    def do_POST(self):
        try:
            if self.requestline.split()[1] not in ("/index-01", "/"):
                raise Reject(404)
            if "Transfer-Encoding" in self.headers or "Content-Encoding" in self.headers:
                raise Reject(400)
            length = header(self.headers, "Content-Length")
            if not re.fullmatch("[0-9]{1,10}", length):
                raise Reject(411)
            if int(length) > MAX_BODY:
                raise Reject(413)
            raw = self.rfile.read(int(length))
            self.read_timer.cancel()
            if len(raw) != int(length):
                raise Reject(400)
            self.server.bridge.receive(self.headers, raw)
        except Reject as exc:
            self.reply(exc.status, exc.message)
        except (OSError, HTTPException, sqlite3.Error):
            self.reply(503)
        except Exception:
            self.reply(500)
        else:
            self.reply(204)


class Server(ThreadingHTTPServer):
    request_queue_size = MAX_CONNECTIONS

    def __init__(self, bridge, **kwargs):
        self.bridge = bridge
        self.slots = threading.BoundedSemaphore(MAX_CONNECTIONS)
        super().__init__(ADDRESS, Handler, **kwargs)

    def process_request(self, request, client_address):
        if not self.slots.acquire(blocking=False):
            with suppress(OSError):
                request.settimeout(1)
                request.sendall(b"HTTP/1.0 503 Service Unavailable\r\nConnection: close\r\n\r\n")
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except Exception:
            self.slots.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.slots.release()

    def handle_error(self, request, client_address):
        pass


if __name__ == "__main__":
    os.umask(0o077)
    try:
        bridge = Bridge(Path.home() / ".local/state/versailles-index", sys.argv[1])
        with closing(bridge.db), Server(bridge) as server:
            server.serve_forever()
    except Exception:
        sys.exit("Versailles Index bridge startup failed")
