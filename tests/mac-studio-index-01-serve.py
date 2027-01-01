"""Exercise LocalAPI HTTP framing and Serve changes using an in-memory transport."""

from copy import deepcopy
from email.parser import BytesHeaderParser
import errno
from hashlib import sha256
import importlib.util
from io import BytesIO
import json
from pathlib import Path
import socket
import ssl
import stat
import subprocess
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, patch


SPEC = importlib.util.spec_from_file_location(
    "index_serve", Path(__file__).resolve().parents[1] / "hosts/mac-studio/index-01/serve.py"
)
app = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(app)
HOST = "mac-studio.example.ts.net"
HP = HOST + ":443"
STATUS = {"BackendState": "Running", "Self": {
    "HostName": "Mac-Studio", "DNSName": HOST + ".", "Online": True,
}}
BEFORE = {
    "TCP": {"443": {"HTTPS": True}, "8765": {"HTTPS": True}},
    "Web": {
        HP: {"Handlers": {"/": {"Proxy": "http://127.0.0.1:3773"}, "/other": {"Text": "hello"}}},
        HOST + ":8765": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:8765"}}},
    },
}
AFTER = deepcopy(BEFORE)
AFTER["Web"][HP]["Handlers"]["/index-01"] = {"Proxy": "http://127.0.0.1:18401"}
UNSIGNED = b"Check Sign requests, signing secret and phone clock.\n"
FUNNEL = b"Funnel not accepted. Use the VPN.\n"


def raw_config(data):
    return data if isinstance(data, bytes) else json.dumps(data, separators=(",", ":")).encode()


def etag(data):
    return sha256(raw_config(data)).hexdigest()


class ServeTests(unittest.TestCase):
    def setUp(self):
        self.status = STATUS
        self.states = [BEFORE, BEFORE, AFTER]
        self.mutations = []
        self.connections = []
        self.codes = [401, 403]
        self.https = MagicMock()
        self.https_response = self.https.return_value.getresponse.return_value.__enter__.return_value
        self.https_response.status = 401
        self.https_response.read.return_value = UNSIGNED
        self.https_response.length = 0
        self.tag_headers = None
        self.read_code = self.write_code = 200
        self.post_reply = b""
        self.info = SimpleNamespace(st_mode=stat.S_IFSOCK | 0o666, st_uid=0)
        for mock in (patch.object(app.sys, "platform", "darwin"),
                     patch.object(app.subprocess, "run", self.cli),
                     patch.object(app, "os", SimpleNamespace(lstat=lambda _: self.info)),
                     patch.object(app.socket, "socket", self.socket),
                     patch.object(app, "HTTPSConnection", self.https),
                     patch.object(app, "HTTPConnection", self.connect)):
            mock.start()
            self.addCleanup(mock.stop)

    def cli(self, args, **kwargs):
        self.assertEqual(tuple(args[:2]), app.CLI)
        self.assertTrue(kwargs["capture_output"])
        self.assertTrue(kwargs["check"])
        self.assertIs(kwargs["stdin"], subprocess.DEVNULL)
        self.assertLessEqual(kwargs["timeout"], 15)
        self.assertEqual(tuple(args[2:]), ("status", "--peers=false", "--json"))
        return subprocess.CompletedProcess(args, 0, stdout=json.dumps(self.status).encode())

    def socket(self, family, kind):
        self.assertEqual((family, kind), (socket.AF_UNIX, socket.SOCK_STREAM))
        sock = MagicMock()
        wire = bytearray()
        sock.sendall.side_effect = wire.extend
        sock.makefile.side_effect = lambda _: self.reply(sock, bytes(wire))
        return sock

    def reply(self, sock, wire):
        sock.connect.assert_called_once_with("/var/run/tailscaled.socket")
        sock.settimeout.assert_called_once_with(10)
        head, body = wire.split(b"\r\n\r\n", 1)
        start, fields = head.split(b"\r\n", 1)
        headers = BytesHeaderParser().parsebytes(fields)
        self.assertEqual(headers.get_all("Host"), ["local-tailscaled.sock"])
        self.assertEqual(headers["Tailscale-Cap"], "152")
        self.assertNotIn("Authorization", headers)
        self.assertNotIn("Origin", headers)
        self.assertNotIn("Referer", headers)
        if start == b"GET /localapi/v0/serve-config HTTP/1.1":
            self.assertFalse(body)
            self.assertNotIn("If-Match", headers)
            code = self.read_code
            payload = raw_config(self.states.pop(0))
            tags = self.tag_headers if self.tag_headers is not None else [etag(payload)]
            meta = "Content-Type: application/json\r\n" + "".join(f"Etag: {t}\r\n" for t in tags)
        else:
            self.assertEqual(start, b"POST /localapi/v0/serve-config HTTP/1.1")
            self.assertEqual(headers["Content-Type"], "application/json")
            self.assertEqual(headers["Content-Length"], str(len(body)))
            self.assertEqual(len(headers.get_all("If-Match", [])), 1)
            self.mutations.append((headers["If-Match"], json.loads(body)))
            code, payload, meta = self.write_code, self.post_reply, ""
        return BytesIO(f"HTTP/1.1 {code} Result\r\n{meta}Content-Length: {len(payload)}\r\n\r\n".encode() + payload)

    def connect(self, host, port, timeout):
        self.assertEqual((host, port), ("127.0.0.1", 18401))
        self.assertLessEqual(timeout, 5)
        conn = MagicMock()
        response = conn.getresponse.return_value.__enter__.return_value
        response.status = self.codes.pop(0)
        response.read.return_value = FUNNEL if response.status == 403 else UNSIGNED
        response.length = 0
        self.connections.append(conn)
        return conn

    def test_add_exact_mount_and_probe_without_credentials(self):
        self.assertEqual(app.manage("add"), f"https://{HOST}/index-01 configured")
        self.assertEqual(self.mutations, [(etag(BEFORE), AFTER)])
        self.assertFalse(self.states)
        self.assertEqual(len(self.connections), 2)
        self.https.assert_not_called()
        for i, conn in enumerate(self.connections):
            method, path, body, headers = conn.request.call_args.args
            self.assertEqual((method, path), ("POST", "/"))
            self.assertNotIn("X-Index-Signature", headers)
            self.assertEqual(headers["X-Index-Test"], "true")
            self.assertEqual(headers["X-Index-Trigger"], "test-event")
            self.assertEqual(headers.get("Tailscale-Funnel-Request"), "?1" if i else None)
            self.assertIn(b'name="test"\r\n\r\ntrue', body)
            self.assertNotIn(b'name="audio"', body)
            conn.close.assert_called_once()

    def test_remove_exact_mount_even_when_receiver_is_down(self):
        self.states = [AFTER, AFTER, BEFORE]
        self.assertEqual(app.manage("remove"), f"https://{HOST}/index-01 absent")
        self.assertEqual(self.mutations, [(etag(AFTER), BEFORE)])
        self.assertFalse(self.connections)
        self.assertFalse(self.states)

    def test_idempotent_and_read_only(self):
        for action, state in (("add", AFTER), ("remove", BEFORE), ("check", AFTER)):
            self.codes = [401, 403]
            self.states = [state, state]
            app.manage(action)
        self.states = [BEFORE]
        with self.assertRaises(app.Refuse):
            app.manage("check")
        self.assertFalse(self.mutations)
        self.https.assert_not_called()

    def test_verify_uses_verified_https_and_just_one_unsigned_test(self):
        self.states = [AFTER, AFTER]
        self.assertEqual(app.manage("verify"), f"https://{HOST}/index-01 verified (unsigned test rejected with HTTP 401)")
        self.https.assert_called_once()
        self.assertEqual(self.https.call_args.args, (HOST, 443))
        context = self.https.call_args.kwargs["context"]
        self.assertTrue(context.check_hostname)
        self.assertEqual(context.verify_mode, ssl.CERT_REQUIRED)
        conn = self.https.return_value
        conn.request.assert_called_once()
        method, path, body, headers = conn.request.call_args.args
        self.assertEqual((method, path), ("POST", "/index-01"))
        self.assertIn(b'name="test"\r\n\r\ntrue', body)
        self.assertNotIn(b'name="audio"', body)
        self.assertEqual(headers["X-Index-Test"], "true")
        self.assertEqual(headers["X-Index-Trigger"], "test-event")
        self.assertNotIn("X-Index-Signature", headers)
        self.assertNotIn("Authorization", headers)
        self.assertNotIn("Tailscale-Funnel-Request", headers)
        self.https_response.read.assert_called_once_with(len(UNSIGNED) + 1)
        conn.close.assert_called_once()
        self.assertFalse(self.mutations)
        self.assertFalse(self.states)

    def test_verify_never_follows_redirects_or_accepts_an_unrelated_401(self):
        for code, body in ((301, UNSIGNED), (307, UNSIGNED), (204, b""), (403, FUNNEL),
                           (401, b"Unauthorized"), (401, UNSIGNED + b"extra")):
            self.states = [AFTER]
            self.codes = [401, 403]
            self.https.reset_mock()
            self.https_response.status = code
            self.https_response.read.return_value = body
            with self.assertRaises(app.Refuse):
                app.manage("verify")
            self.https.assert_called_once()
            self.https.return_value.request.assert_called_once()
        self.assertFalse(self.mutations)

    def test_verify_never_probes_absent_foreign_or_public_target(self):
        conflict = deepcopy(AFTER)
        conflict["Web"][HP]["Handlers"]["/index-01"] = {"Proxy": "http://127.0.0.1:9999"}
        for state in (BEFORE, conflict, AFTER | {"AllowFunnel": {HP: True}},
                      AFTER | {"Foreground": {"session": {"TCP": {"443": {"HTTPS": True}}}}}):
            self.states = [state]
            with self.assertRaises(app.Refuse):
                app.manage("verify")
        self.assertFalse(self.mutations)
        self.https.assert_not_called()

    def test_verify_rejects_changes_while_probing(self):
        self.states = [AFTER, BEFORE]
        with self.assertRaisesRegex(app.Refuse, "state changed"):
            app.manage("verify")
        self.assertFalse(self.mutations)

    def test_bad_certificate_stops_without_retry_or_change(self):
        self.states = [AFTER]
        error = ssl.SSLCertVerificationError(1, "private certificate detail")
        error.verify_code = 20
        self.https.return_value.request.side_effect = error
        with self.assertRaisesRegex(app.Refuse, "Serve HTTPS self-check.*TLS certificate verification.*verify_code=20") as ctx:
            app.manage("verify")
        self.assertNotIn("private", str(ctx.exception))
        self.https.assert_called_once()
        self.https.return_value.close.assert_called_once()
        self.assertFalse(self.mutations)

    def test_https_error_classification_and_redaction(self):
        for error, detail in (
            (socket.gaierror(socket.EAI_NONAME, "private DNS"), f"DNS lookup (errno={socket.EAI_NONAME})"),
            (ConnectionRefusedError(errno.ECONNREFUSED, "private address"), f"ECONNREFUSED (errno={errno.ECONNREFUSED})"),
            (TimeoutError("private timeout"), "timeout"),
            (ssl.SSLError(1, "private SSL"), "TLS (errno=1)"),
            (app.HTTPException("private header"), "HTTP protocol"),
        ):
            with self.subTest(detail=detail):
                self.states = [AFTER]
                self.codes = [401, 403]
                self.https.reset_mock()
                self.https.return_value.request.side_effect = error
                with self.assertRaises(app.Refuse) as ctx:
                    app.manage("verify")
                self.assertEqual(str(ctx.exception), f"Serve HTTPS self-check failed during {detail}.")
                self.https.return_value.request.assert_called_once()
                self.https.return_value.close.assert_called_once()
        self.assertFalse(self.mutations)

    def test_serve_and_local_bridge_errors_have_distinct_stages(self):
        self.states = [AFTER]
        denied = PermissionError(errno.EPERM, "private socket")
        with patch.object(app.LocalAPI, "connect", side_effect=denied):
            with self.assertRaisesRegex(app.Refuse, "Tailscale LocalAPI GET.*EPERM") as ctx:
                app.manage("verify")
            self.assertNotIn("private", str(ctx.exception))
        for codes, stage in (([503], "signature"), ([401, 503], "Funnel")):
            self.states = [AFTER]
            self.codes = codes
            with self.assertRaisesRegex(app.Refuse, f"Local bridge {stage} check.*HTTP 503"):
                app.manage("verify")
        self.assertFalse(self.mutations)
        self.https.assert_not_called()

    def test_self_check_shows_only_status_on_unexpected_body(self):
        self.states = [AFTER]
        self.https_response.read.return_value = b"private upstream response"
        with self.assertRaisesRegex(app.Refuse, "Serve HTTPS self-check.*HTTP 401") as ctx:
            app.manage("verify")
        self.assertNotIn("private", str(ctx.exception))
        self.assertFalse(self.mutations)

    def test_unsafe_or_unclear_input(self):
        for bad in (None, {}, b"invalid", b'{"Web":{},"Web":{}}',
                    {"Unknown": {}}, {"Services": None}, {"TCP": {"443": {"HTTPS": 1}}},
                    {"TCP": {"443": {"TCPForward": "127.0.0.1:3773"}}},
                    {"Web": None}, {"Web": {HP: {"Handlers": {}}}},
                    {"Web": BEFORE["Web"] | {"other.example.ts.net:443": {}}},
                    {"AllowFunnel": {HP: True}}, {"AllowFunnel": None},
                    {"AllowFunnel": {HP: False}}, {"AllowFunnel": {HOST + ":8443": True}},
                    {"Foreground": {"id": {"AllowFunnel": {HP: True}}}}, {"Foreground": []}):
            with self.subTest(bad=bad):
                self.states = [BEFORE | bad if isinstance(bad, dict) and bad else bad]
                with self.assertRaises(app.Refuse):
                    app.manage("add")
        self.assertFalse(self.connections)
        self.assertFalse(self.mutations)

    def test_foreign_mount_is_never_adopted_or_deleted(self):
        for path in ("/", "/index-01", "/index-01/", "/index-01/other", "/other/../index-01"):
            for action in ("add", "remove"):
                state = deepcopy(BEFORE)
                state["Web"][HP]["Handlers"][path] = {"Proxy": "http://127.0.0.1:9999"}
                self.states = [state]
                with self.assertRaises(app.Refuse):
                    app.manage(action)
        self.assertFalse(self.mutations)

    def test_wrong_or_offline_node(self):
        for change in ({"Online": False}, {"HostName": "laptop"}, {"DNSName": "invalid."},
                       {"DNSName": "mac-studio.example.ts.net.invalid."}):
            self.status = STATUS | {"Self": STATUS["Self"] | change}
            with self.assertRaises(app.Refuse):
                app.manage("add")
        with patch.object(app.sys, "platform", "linux"), self.assertRaises(app.Refuse):
            app.manage("add")
        self.assertFalse(self.mutations)

    def test_reject_insecure_or_wrong_receiver(self):
        for codes in ([204], [404], [401, 401], [401, 204]):
            self.codes = codes
            self.states = [BEFORE]
            with self.assertRaises(app.Refuse):
                app.manage("add")
        self.assertFalse(self.mutations)

    def test_guard_changes_before_and_after_write(self):
        changed = deepcopy(BEFORE)
        del changed["Web"][HP]["Handlers"]["/other"]
        self.states = [BEFORE, changed]
        with self.assertRaisesRegex(app.Refuse, "before update"):
            app.manage("add")
        self.assertFalse(self.mutations)
        self.states = [BEFORE, BEFORE, AFTER | {"Services": {"example": {}}}]
        self.codes = [401, 403]
        with self.assertRaisesRegex(app.Refuse, "after update"):
            app.manage("add")
        self.assertEqual(len(self.mutations), 1)

    def test_no_write_without_a_single_matching_etag(self):
        tag = etag(BEFORE)
        for headers in ([], [""], ["*"], ['"' + tag + '"'], [etag(AFTER)], [tag, tag]):
            self.tag_headers = headers
            self.states = [BEFORE]
            with self.assertRaisesRegex(app.Refuse, "ETag"):
                app.manage("add")
        for invalid in (None, "", "*", '"quoted"', "invalid"):
            with self.assertRaisesRegex(app.Refuse, "precondition"):
                app.request("POST", b"{}", invalid)
        self.assertFalse(self.mutations)
        self.assertFalse(self.connections)

    def test_precondition_failure_is_final(self):
        self.write_code = 412
        for action, old, new in (("add", BEFORE, AFTER), ("remove", AFTER, BEFORE)):
            self.states = [old, old]
            self.mutations = []
            with self.assertRaisesRegex(app.Refuse, "412"):
                app.manage(action)
            self.assertEqual(self.mutations, [(etag(old), new)])
            self.assertFalse(self.states)

    def test_unauthorized_and_unexpected_responses_are_fatal(self):
        self.read_code = 403
        with self.assertRaisesRegex(app.Refuse, "403"):
            app.manage("add")
        self.assertFalse(self.mutations)
        self.read_code = 200
        for code in (401, 403, 500, 302, 200):
            self.states = [AFTER, AFTER]
            self.write_code = code
            self.post_reply = b"private error"
            self.mutations = []
            with self.assertRaises(app.Refuse) as ctx:
                app.manage("remove")
            self.assertNotIn("private", str(ctx.exception))
            self.assertEqual(len(self.mutations), 1)

    def test_socket_must_be_system_owned(self):
        for mode, uid in ((stat.S_IFREG, 0), (stat.S_IFLNK, 0), (stat.S_IFSOCK, 501)):
            self.info.st_mode, self.info.st_uid = mode, uid
            with self.assertRaisesRegex(app.Refuse, "Unix socket"):
                app.manage("add")
        self.assertFalse(self.mutations)

    def test_no_raw_command_errors(self):
        error = subprocess.CalledProcessError(1, ["private"], stderr=b"private")
        with patch.object(app.subprocess, "run", side_effect=error), self.assertRaises(app.Refuse) as ctx:
            app.manage("add")
        self.assertNotIn("private", str(ctx.exception))
        self.assertFalse(self.mutations)


if __name__ == "__main__":
    unittest.main()
