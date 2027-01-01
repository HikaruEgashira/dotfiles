"""Synthetic Index 01 requests, anonymous socket pairs and optional loopback integration."""

from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager, redirect_stderr, redirect_stdout, suppress
from email.parser import BytesParser
from hashlib import sha256
from http.client import HTTPConnection, HTTPResponse, parse_headers
from io import BytesIO, StringIO
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch
import hmac
import importlib.util
import json
import os
import shutil
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import wave

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("index", ROOT / "hosts/mac-studio/index-01/receiver.py")
app = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(app)
FFMPEG = shutil.which("ffmpeg")
LIVE = "--live-sockets" in sys.argv
if LIVE:
    sys.argv.remove("--live-sockets")
BOUNDARY = "310b2a67-bc68-48a2-9383-0d6271614827"
DELIVERY = "架空の録音-01"
DIGEST = sha256(DELIVERY.encode()).hexdigest()
PHONE = "phone text must never be forwarded"
TEXT = '架空の「メモ」\n二行目 "abc"'


def part(name, value, media=None):
    disposition = f'Content-Disposition: form-data; name="{name}"'
    if media:
        disposition += f'; filename="recording.m4a"\r\nContent-Type: {media}'
    return f"--{BOUNDARY}\r\n{disposition}\r\n\r\n".encode() + value + b"\r\n"


def request(key, audio=None, *, delivery=DELIVERY, trigger="single-click-hold", test=False,
            timestamp=None, fields=None, override=None, extra="", method="POST", path="/index-01",
            media="audio/mp4", transcription=None):
    if fields is None:
        fields = part("recordedAt", b"1730000000123") + part("client", b"ring")
    if audio is not None:
        fields += part("audio", audio, media)
    if test:
        trigger = "test-event"
        fields += part("test", b"true")
        transcription = "Index webhook test event"
    if transcription is not None:
        fields += part("transcription", transcription.encode())
    body = fields + f"--{BOUNDARY}--\r\n".encode()
    timestamp = str(int(time.time()) if timestamp is None else timestamp)
    prefix = "\n".join(("v1", timestamp, delivery, trigger, "1" if test else "0", "")).encode()
    headers = {
        "Host": "localhost", "Content-Type": f'multipart/form-data; boundary="{BOUNDARY}"',
        "Content-Length": str(len(body)), "X-Index-Webhook-Version": "1",
        "X-Index-Timestamp": timestamp, "X-Index-Delivery": delivery, "X-Index-Trigger": trigger,
        "X-Index-Signature": hmac.digest(key, prefix + body, "sha256").hex(),
    }
    if test:
        headers["X-Index-Test"] = "true"
    if audio is not None:
        headers["X-Audio-Size"] = str(len(audio))
    headers.update(override or {})
    rows = "".join(f"{k}: {v}\r\n" for k, v in headers.items() if v is not None)
    return f"{method} {path} HTTP/1.1\r\n{rows}{extra}\r\n".encode() + body


def exchange(sock, raw):
    with sock:
        sock.settimeout(8)
        with suppress(BrokenPipeError):
            sock.sendall(raw)
        with HTTPResponse(sock) as response:
            response.begin()
            return response.status, response.read()


def fake_omlx(sock, body, status=200):
    with sock, sock.makefile("rb") as reader:
        sock.settimeout(8)
        line = reader.readline()
        headers = parse_headers(reader)
        content = reader.read(int(headers["Content-Length"]))
        if body is None:
            sock.recv(1)
        else:
            sock.sendall(f"HTTP/1.0 {status} response\r\nContent-Length: {len(body)}\r\n\r\n".encode() + body)
        return line, headers, content


def fake_inbox(sock, reply):
    with sock, sock.makefile("rb") as reader:
        sock.settimeout(8)
        frame = reader.readline(128 * 1024)
        if reply is None:
            sock.recv(1)
        else:
            sock.sendall(reply)
        return frame


def tone(root, name, source):
    target = root / name
    subprocess.run([FFMPEG, "-nostdin", "-v", "error", "-f", "lavfi", "-i", source,
                    "-c:a", "aac", "-ac", "1", "-ar", "16000", str(target)], check=True)
    return target.read_bytes()


class IndexTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cls.audio = tone(root, "tone.m4a", "sine=frequency=780:sample_rate=16000:duration=1")
            cls.silence = tone(root, "silence.m4a", "anullsrc=r=16000:cl=mono:d=3")
            cls.long = tone(root, "long.m4a", "sine=frequency=440:sample_rate=16000:duration=35")

    def setUp(self):
        # Darwin limits Unix socket paths to 103 bytes, even under a long TMPDIR.
        tmp = tempfile.TemporaryDirectory(dir="/tmp" if LIVE else None)
        self.addCleanup(tmp.cleanup)
        self.state = Path(tmp.name) / "state"
        self.bridge = app.Bridge(self.state, FFMPEG)
        self.addCleanup(self.bridge.db.close)
        self.server = app.Server(self.bridge, bind_and_activate=False)
        self.addCleanup(self.server.server_close)
        self.key = self.bridge.key
        self.pool = ThreadPoolExecutor(max_workers=5)
        self.addCleanup(self.pool.shutdown)

    def send(self, raw):
        receiver, sender = socket.socketpair()
        self.server.process_request(receiver, ("127.0.0.1", 10001))
        return exchange(sender, raw)

    def check(self, expected, *args, **kwargs):
        status, body = self.send(request(self.key, *args, **kwargs))
        self.assertEqual(status, expected, body)
        return body

    def receipts(self):
        return self.bridge.db.execute("SELECT id FROM accepted").fetchall()

    def test_private_state_and_stable_key(self):
        self.assertEqual(self.state.stat().st_mode & 0o777, 0o700)
        for name in ("signing-secret", "accepted.sqlite3"):
            self.assertEqual((self.state / name).stat().st_mode & 0o777, 0o600)
        self.assertRegex(self.key, rb"^[0-9a-f]{64}$")
        self.assertEqual(self.key, app.load_secret(self.state))
        (self.state / "signing-secret").write_bytes(b"  " + self.key + b"\n")
        self.assertEqual(self.key, app.load_secret(self.state))
        with self.assertRaises(ValueError):
            app.Bridge(self.state, "ffmpeg")
        link = self.state / "alias"
        link.symlink_to(self.state, target_is_directory=True)
        with self.assertRaises(OSError):
            app.Bridge(link, FFMPEG)
        other = self.state / "other"
        other.mkdir()
        (other / "signing-secret").symlink_to(self.state / "signing-secret")
        with self.assertRaises(OSError):
            app.load_secret(other)

    def test_signed_test_event_and_funnel(self):
        with patch.object(app, "decode") as decode, patch.object(app, "deliver") as deliver:
            for path in ("/", "/index-01"):
                self.assertEqual(self.check(204, test=True, path=path), b"")
            for value in ("", "1", "false", "true"):
                self.check(403, test=True, override={"tAiLsCaLe-fUnNeL-ReQuEsT": value})
            self.check(403, self.audio, override={"Tailscale-Funnel-Request": "1"})
            self.check(403, method="GET", override={"Tailscale-Funnel-Request": ""})
            self.check(400, self.audio, test=True)
            self.check(400, test=True, override={"X-Index-Test": None})
            self.check(401, test=True, override={"X-Index-Signature": None})
            self.check(400, test=True, fields=part("client", b"ring"))
            decode.assert_not_called()
            deliver.assert_not_called()
            self.assertEqual(self.receipts(), [])

    def test_signed_headers_and_raw_body(self):
        now = int(time.time())
        with patch.object(app.time, "time", return_value=now), patch.object(app, "recording") as parse:
            for stamp in (now - 301, now + 301, "0.0", "+123", "x" * 500):
                self.check(401, self.audio, timestamp=stamp)
            for name, value, expected in [
                ("X-Index-Webhook-Version", "2", 400), ("X-Index-Webhook-Version", None, 400),
                ("X-Index-Timestamp", None, 401), ("X-Index-Delivery", "", 400),
                ("X-Index-Delivery", "substitute", 401), ("X-Index-Delivery", "d" * 257, 400),
                ("X-Index-Trigger", "double-click-hold", 401), ("X-Index-Trigger", "unknown", 400),
                ("X-Index-Test", "true", 400), ("X-Index-Signature", "0" * 64, 401),
                ("X-Index-Signature", None, 401),
            ]:
                self.check(expected, self.audio, override={name: value})
            self.check(400, self.audio, extra="X-Index-Delivery: duplicate\r\n")
            altered = request(self.key, self.audio).replace(b"ring\r\n", b"fake\r\n")
            self.assertEqual(self.send(altered)[0], 401)
            parse.assert_not_called()
            self.check(204, test=True, timestamp=now - 300)
            self.check(204, test=True, timestamp=now + 300)

    def test_http_and_form_limits(self):
        with patch.object(app, "decode") as decode:
            for path in ("/", "/index-01"):
                self.assertIn("Index 01 の受信先に接続しました", self.check(405, method="GET", path=path).decode())
            self.assertEqual(self.receipts(), [])
            self.check(404, path="/index-01/extra")
            self.check(404, path="//index-01")
            self.check(400, extra="Content-Length: 0\r\n")
            self.check(400, extra="Transfer-Encoding: chunked\r\n")
            self.check(411, override={"Content-Length": None})
            self.check(413, override={"Content-Length": str(app.MAX_BODY + 1)})
            self.check(415, override={"Content-Type": "application/json"})
            self.check(400, override={"Content-Type": "multipart/form-data; boundary=wrong"})
            self.check(422, transcription=PHONE)
            self.check(422, b"")
            self.check(400, self.audio, media="text/plain")
            self.check(400, self.audio, override={"X-Audio-Size": "2"})
            self.check(400, self.audio, fields=part("client", b"other") + part("recordedAt", b"1234"))
            self.check(400, self.audio, fields=part("client", b"ring") + part("recordedAt", b"now"))
            self.check(400, self.audio, fields=part("client", b"ring") + part("recordedAt", b"1730000000"))
            fields = part("client", b"ring") + part("recordedAt", b"1730000000123")
            self.check(400, self.audio, fields=fields + part("audio", self.audio, "audio/mp4"))
            self.check(422, self.audio, fields=fields + part("test", b"true"))
            self.check(400, self.audio, fields=fields + part("other", b"") * 16)
            with patch.object(app, "MAX_AUDIO", 1):
                self.check(413, self.audio)
            decode.assert_not_called()

    def test_real_decode_boundaries_and_silence(self):
        self.assertGreater(self.long.index(b"moov"), self.long.index(b"mdat"))
        wav = app.decode(self.long, FFMPEG, self.state)
        with wave.open(BytesIO(wav)) as reader:
            self.assertEqual(reader.getparams()[:3], (1, 2, 16000))
            self.assertAlmostEqual(reader.getnframes() / 16000, 35, delta=0.1)
        with patch.object(app, "transcribe") as asr:
            self.check(422, b"not an audio file")
            self.check(422, self.long[:1024])
            self.assertIn(b"Silent", self.check(422, self.silence))
            with patch.object(app, "MAX_PCM", 32000):
                self.check(413, self.long)
            with patch.object(app, "DECODE_SECONDS", 0.001):
                self.check(503, self.audio)
            asr.assert_not_called()
        self.assertEqual({p.name for p in self.state.iterdir()}, {"signing-secret", "accepted.sqlite3"})

    def test_quiet_audio_threshold(self):
        def samples(args, **kwargs):
            kwargs["stdout"].write(struct.pack("<hh", -peak, peak))
            return SimpleNamespace(returncode=0)

        with patch.object(app.subprocess, "run", side_effect=samples):
            peak = 16
            with self.assertRaises(app.Reject) as error:
                app.decode(self.audio, FFMPEG, self.state)
            self.assertEqual(error.exception.status, 422)
            peak = 17
            self.assertTrue(app.decode(self.audio, FFMPEG, self.state).startswith(b"RIFF"))

    @contextmanager
    def asr_wire(self, body, status=200):
        client, peer = socket.socketpair()
        result = self.pool.submit(fake_omlx, peer, body, status)
        conn = HTTPConnection(*app.OMLX, timeout=4)
        client.settimeout(4)
        conn.connect = lambda: setattr(conn, "sock", client)
        with client, patch.object(app, "HTTPConnection", return_value=conn) as factory:
            yield result
            factory.assert_called_once_with("127.0.0.1", 18372, timeout=app.OMLX_SECONDS)

    @contextmanager
    def inbox_wire(self, reply):
        client, peer = socket.socketpair()
        result = self.pool.submit(fake_inbox, peer, reply)
        info = SimpleNamespace(st_mode=stat.S_IFSOCK | 0o600, st_uid=os.geteuid())
        inbox = self.state / "inbox.sock"

        class Connected(socket.socket):
            def connect(self, path):
                if path != str(inbox):
                    raise AssertionError("wrong inbox")

        sock = Connected(fileno=client.detach())
        api = SimpleNamespace(socket=Mock(return_value=sock), AF_UNIX=socket.AF_UNIX,
                              SOCK_STREAM=socket.SOCK_STREAM, SHUT_RDWR=socket.SHUT_RDWR)
        with sock, patch.object(app, "socket", api), patch.object(Path, "lstat", return_value=info):
            yield result
            api.socket.assert_called_once_with(socket.AF_UNIX, socket.SOCK_STREAM)

    def assert_asr_request(self, request_data):
        line, headers, content = request_data
        self.assertEqual(line, b"POST /v1/audio/transcriptions HTTP/1.1\r\n")
        mime = BytesParser().parsebytes(b"Content-Type: " + headers["Content-Type"].encode() + b"\r\n\r\n" + content)
        parts = {p.get_param("name", header="Content-Disposition"): p for p in mime.get_payload()}
        self.assertEqual(set(parts), {"file", "model", "language", "response_format"})
        for key, value in [("model", "whisper-turbo"), ("language", "ja"), ("response_format", "json")]:
            self.assertEqual(parts[key].get_payload(), value)
        self.assertEqual(parts["file"].get_content_type(), "audio/wav")
        with wave.open(BytesIO(parts["file"].get_payload(decode=True))) as reader:
            self.assertEqual(reader.getparams()[:3], (1, 2, 16000))
            self.assertGreaterEqual(reader.getnframes(), 16000)
        self.assertNotIn(PHONE.encode(), content)
        self.assertNotIn(self.key, content)

    def assert_frame(self, frame):
        self.assertTrue(frame.endswith(b"\n"))
        self.assertEqual(frame.count(b"\n"), 1)
        self.assertIn("架空".encode(), frame)
        self.assertEqual(json.loads(frame), {"id": DIGEST, "text": TEXT})

    def test_both_real_audio_and_ack_restart(self):
        body = json.dumps({"text": TEXT}, ensure_ascii=False).encode()
        output = StringIO()
        with (self.asr_wire(body) as asr, self.inbox_wire(b"ok\n") as ipc,
              redirect_stdout(output), redirect_stderr(output)):
            self.check(204, self.audio, transcription=PHONE, trigger="double-click-hold", path="/")
            self.check(404, path="/private-" + PHONE.split()[0])
        self.assertEqual(output.getvalue(), "")
        self.assert_asr_request(asr.result())
        self.assert_frame(ipc.result())
        self.assertEqual(self.receipts(), [(DIGEST,)])
        self.assertEqual({p.name for p in self.state.iterdir()}, {"signing-secret", "accepted.sqlite3"})
        db = (self.state / "accepted.sqlite3").read_bytes()
        for value in (self.key, PHONE.encode(), TEXT.encode(), DELIVERY.encode(), self.audio):
            self.assertNotIn(value, db)
        self.server.bridge = app.Bridge(self.state, FFMPEG)
        self.addCleanup(self.server.bridge.db.close)
        with patch.object(app, "decode") as decode:
            self.check(204, self.audio)
            self.check(401, self.audio, override={"X-Index-Signature": None})
            decode.assert_not_called()
        with self.bridge.db:
            self.bridge.db.execute("UPDATE accepted SET received = ?", (int(time.time()) - 31 * 86400,))
        restarted = app.Bridge(self.state, FFMPEG)
        restarted.db.close()
        self.assertEqual(self.receipts(), [])

    def test_only_acknowledged_ids_persist(self):
        with patch.object(app, "decode", return_value=b"wav"), patch.object(app, "transcribe", return_value=TEXT):
            self.check(503, self.audio)
            for response, expected in [(b"busy\n", 503), (b"invalid\n", 422), (b"", 503),
                                       (b"ok", 503), (b"ok\r\n", 503), (b"x" * 128, 503),
                                       (b"duplicate\n", 204)]:
                self.assertEqual(self.receipts(), [])
                with self.inbox_wire(response) as ipc:
                    self.check(expected, self.audio)
                self.assert_frame(ipc.result())
            self.assertEqual(self.receipts(), [(DIGEST,)])

    def test_upstream_errors_no_fallback(self):
        responses = [
            (307, b"redirect", 503), (500, b"error", 503), (200, b"bad json", 502),
            (200, b"\xff", 502), (200, b"{}", 422), (200, b'{"text": "  "}', 422),
            (200, json.dumps({"text": "日" * 5462}).encode(), 422),
            (200, b" " * (app.MAX_REPLY + 1), 502),
        ]
        with patch.object(app, "decode", return_value=b"wav"), patch.object(app, "deliver") as deliver:
            for status, data, code in responses:
                with self.subTest(status=status, size=len(data)), self.asr_wire(data, status) as asr:
                    self.check(code, self.audio, transcription=PHONE)
                    asr.result()
            deliver.assert_not_called()
            self.assertEqual(self.receipts(), [])
            with self.asr_wire(json.dumps({"text": "日" * 5461 + "a"}).encode()):
                self.check(204, self.audio)
            self.assertEqual(len(deliver.call_args.args[2].encode()), app.MAX_TEXT)

    def test_processing_is_bounded_and_retryable(self):
        started, release = threading.Event(), threading.Event()

        def blocked(wav):
            started.set()
            if not release.wait(5):
                raise AssertionError("timed out")
            return TEXT

        with (patch.object(app, "decode", return_value=b"wav") as decode,
              patch.object(app, "transcribe", side_effect=blocked),
              patch.object(app, "deliver") as deliver):
            first = self.pool.submit(self.send, request(self.key, self.audio))
            try:
                self.assertTrue(started.wait(2))
                self.check(503, self.audio)
                with patch.object(app, "MAX_JOBS", 1):
                    self.check(503, self.audio, delivery="another")
                self.assertEqual(self.receipts(), [])
            finally:
                release.set()
            self.assertEqual(first.result()[0], 204)
            self.check(204, self.audio)
            decode.assert_called_once()
            deliver.assert_called_once()
            self.assertEqual(self.receipts(), [(DIGEST,)])

    def test_unresponsive_services_do_not_acknowledge(self):
        with patch.object(app, "decode", return_value=b"wav"):
            with patch.object(app, "OMLX_SECONDS", 0.1), self.asr_wire(None) as asr:
                self.check(503, self.audio)
                asr.result(timeout=2)
            with (patch.object(app, "IPC_SECONDS", 0.1), patch.object(app, "transcribe", return_value=TEXT),
                  self.inbox_wire(None) as ipc):
                self.check(503, self.audio)
                self.assert_frame(ipc.result(timeout=2))
        self.assertEqual(self.receipts(), [])

    def test_worker_cap_and_idle_timeout(self):
        endpoints = []
        with patch.object(app, "READ_SECONDS", 0.3):
            try:
                for i in range(app.MAX_CONNECTIONS):
                    receiver, sender = socket.socketpair()
                    endpoints.append(sender)
                    self.server.process_request(receiver, ("127.0.0.1", i))
                receiver, sender = socket.socketpair()
                with sender:
                    sender.settimeout(1)
                    self.server.process_request(receiver, ("127.0.0.1", 0))
                    self.assertIn(b"503", sender.recv(1024))
                for sender in endpoints:
                    sender.settimeout(2)
                    self.assertEqual(sender.recv(1024), b"")
            finally:
                for sender in endpoints:
                    sender.close()

    @unittest.skipUnless(LIVE, "run with --live-sockets to also bind temporary TCP and Unix sockets")
    def test_loopback_to_unix(self):
        self.assertEqual(app.ADDRESS, ("127.0.0.1", 18401))
        self.assertEqual(app.OMLX, ("127.0.0.1", 18372))
        with (socket.socket() as omlx, socket.socket(socket.AF_UNIX) as inbox,
              patch.object(app, "ADDRESS", ("127.0.0.1", 0)), app.Server(self.bridge) as server):
            omlx.bind(("127.0.0.1", 0))
            inbox.bind(str(self.state / "inbox.sock"))
            for listener in (omlx, inbox):
                listener.settimeout(8)
                listener.listen(1)
            with patch.object(app, "OMLX", omlx.getsockname()):
                server.timeout = 8
                handling = self.pool.submit(server.handle_request)
                asr = self.pool.submit(lambda: fake_omlx(omlx.accept()[0], json.dumps({"text": TEXT}).encode()))
                ipc = self.pool.submit(lambda: fake_inbox(inbox.accept()[0], b"ok\n"))
                client = socket.create_connection(server.server_address, timeout=5)
                self.assertEqual(exchange(client, request(self.key, self.audio)), (204, b""))
                handling.result()
                self.assert_asr_request(asr.result())
                self.assert_frame(ipc.result())
                self.assertEqual(self.receipts(), [(DIGEST,)])


if __name__ == "__main__":
    unittest.main()
