"""ghtkn agent の passphrase を Windows の DPAPI (CurrentUser) で保管し、agent を解除する (WSL 専用)。

平文は pipe と擬似端末だけを通し、引数・環境変数・ファイル・出力に載せない。
"""

import argparse
import base64
import binascii
import ctypes
import getpass
import os
import pty
import select
import subprocess
import sys
import tempfile
import termios
import time

PR_SET_DUMPABLE = 4
PROMPT = b"Enter the agent passphrase: "
CREATE_PROMPT = b"Enter a new agent passphrase: "
CONFIRM_PROMPT = b"(y/N)"
# tty の canonical mode は 1 行 4096 byte で切り詰める
MAX_BYTES = 4000

# cmdlet の pipeline に値を流すと PowerShell の module logging に残りうるため、.NET の呼び出しだけで完結させる
POWERSHELL = (
    "$ErrorActionPreference = 'Stop'; "
    "try {{ "
    "Add-Type -AssemblyName System.Security; "
    "$in = [Convert]::FromBase64String([Console]::In.ReadToEnd().Trim()); "
    "$out = [Security.Cryptography.ProtectedData]::{method}("
    "$in, $null, [Security.Cryptography.DataProtectionScope]::CurrentUser); "
    "[Console]::Out.Write([Convert]::ToBase64String($out)) "
    "}} catch {{ exit 1 }}"
)


class HelperError(Exception):
    """利用者に見せてよい、秘密を含まない失敗理由。"""


def dpapi(powershell, method, data, timeout):
    try:
        result = subprocess.run(
            [
                powershell,
                "-NoLogo",
                "-NoProfile",
                "-NonInteractive",
                "-Command",
                POWERSHELL.format(method=method),
            ],
            input=base64.b64encode(data),
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=timeout,
            check=False,
        )
        out = base64.b64decode(result.stdout.strip(), validate=True)
    except (OSError, subprocess.TimeoutExpired, binascii.Error):
        out = b""
    else:
        if result.returncode != 0:
            out = b""
    if not out:
        # 子プロセスの出力は秘密を含みうるので理由に載せない。from None で traceback の連鎖も断つ
        raise HelperError(f"DPAPI {method} failed") from None
    return out


def valid(passphrase):
    return 0 < len(passphrase) <= MAX_BYTES and not any(
        b < 0x20 or b == 0x7F for b in passphrase
    )


def register(args):
    if not sys.stdin.isatty():
        raise HelperError("register needs a terminal")
    passphrase = getpass.getpass("ghtkn agent passphrase: ").encode()
    if getpass.getpass("Confirm: ").encode() != passphrase:
        raise HelperError("passphrases do not match")
    if not valid(passphrase):
        raise HelperError("passphrase is empty, too long or has control characters")
    blob = dpapi(args.powershell, "Protect", passphrase, args.timeout)
    if dpapi(args.powershell, "Unprotect", blob, args.timeout) != passphrase:
        raise HelperError("DPAPI round trip mismatch")

    directory = os.path.dirname(args.store)
    os.makedirs(directory, mode=0o700, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=directory)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(base64.b64encode(blob) + b"\n")
        os.replace(tmp, args.store)
    except BaseException:
        os.unlink(tmp)
        raise
    print("registered; the passphrase itself is checked at the next unlock")


def unlock(args):
    try:
        with open(args.store, "rb") as f:
            blob = base64.b64decode(f.read().strip(), validate=True)
    except FileNotFoundError:
        raise HelperError("no stored passphrase; run register first") from None
    except (OSError, binascii.Error):
        raise HelperError("stored passphrase is unreadable") from None
    passphrase = dpapi(args.powershell, "Unprotect", blob, args.timeout)
    if not valid(passphrase):
        raise HelperError("stored passphrase is invalid")
    feed(args.ghtkn, passphrase, args.timeout)
    print("ghtkn agent is unlocked")


def feed(ghtkn, passphrase, timeout):
    """ghtkn は端末以外から passphrase を読まないので、擬似端末越しに prompt へ答える。"""
    master, slave = pty.openpty()
    attrs = termios.tcgetattr(slave)
    attrs[3] &= ~(termios.ECHO | termios.ECHONL)
    termios.tcsetattr(slave, termios.TCSANOW, attrs)
    try:
        # WSL では refresh token を有効化しないため --enable-refresh を付けない (ghauth.sh)
        child = subprocess.Popen(
            [ghtkn, "agent", "unlock"],
            stdin=slave,
            stdout=slave,
            stderr=slave,
            start_new_session=True,
        )
    except OSError:
        os.close(master)
        raise HelperError("could not run ghtkn") from None
    finally:
        os.close(slave)

    seen = b""
    sent = False
    deadline = time.monotonic() + timeout
    try:
        while True:
            left = deadline - time.monotonic()
            if left <= 0 or not select.select([master], [], [], left)[0]:
                raise HelperError("ghtkn agent unlock timed out")
            try:
                chunk = os.read(master, 4096)
            except OSError:  # Linux は子が slave を閉じると EIO を返す
                chunk = b""
            if not chunk:
                break
            seen += chunk
            if CREATE_PROMPT in seen:
                raise HelperError("the agent has no key yet; run ghauth first")
            # 中断しても ghtkn は exit 0 を返すので、破棄の確認が出た時点で失敗にする
            if CONFIRM_PROMPT in seen:
                raise HelperError("stored refresh tokens need confirmation; run ghauth")
            if not sent and PROMPT in seen:
                os.write(master, passphrase + b"\n")
                sent = True
        code = child.wait(timeout=max(deadline - time.monotonic(), 1))
    except subprocess.TimeoutExpired:
        raise HelperError("ghtkn agent unlock timed out") from None
    finally:
        if child.poll() is None:
            child.kill()
            child.wait()
        os.close(master)
    if code != 0:
        raise HelperError("ghtkn agent unlock failed")


def main():
    parser = argparse.ArgumentParser(prog="ghtkn-unlock")
    parser.add_argument("--ghtkn", required=True)
    parser.add_argument("--powershell", required=True)
    parser.add_argument("--store", required=True)
    parser.add_argument("--timeout", type=float, default=60)
    parser.add_argument("command", choices=["register", "unlock"])
    args = parser.parse_args()
    # 同一ユーザーの別プロセスによるメモリ読み取りと core dump を防ぐ (ghtkn 本体と同じ)
    ctypes.CDLL(None).prctl(PR_SET_DUMPABLE, 0, 0, 0, 0)
    try:
        {"register": register, "unlock": unlock}[args.command](args)
    except HelperError as e:
        print(f"ghtkn-unlock: {e}. ghauth still unlocks by hand", file=sys.stderr)
        return 1
    except (KeyboardInterrupt, EOFError):
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
