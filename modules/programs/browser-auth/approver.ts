import * as fs from "node:fs";
import { dlopen, ptr } from "bun:ffi";
import { createPrivateKey, createHash, randomBytes, sign } from "node:crypto";
import { parseArgs } from "node:util";
import { isIP } from "node:net";
const darwin = process.platform === "darwin";
const { getsockopt } = dlopen(
  darwin ? "/usr/lib/libSystem.B.dylib" : "libc.so.6",
  { getsockopt: { args: ["i32", "i32", "i32", "ptr", "ptr"], returns: "i32" } },
).symbols;
export function peerPid(fd: number) {
  if (!Number.isInteger(fd) || fd < 0) return null;
  const credentials = new Int32Array(3),
    size = darwin ? 4 : 12,
    length = new Uint32Array([size]);
  // LOCAL_PEERPID on Darwin, SO_PEERCRED on Linux.
  if (
    getsockopt(
      fd,
      darwin ? 0 : 1,
      darwin ? 2 : 17,
      ptr(credentials),
      ptr(length),
    ) !== 0 ||
    length[0] !== size
  )
    return null;
  return credentials[0] > 0 ? credentials[0] : null;
}
function output(cmd: string[], env = process.env) {
  const r = Bun.spawnSync(cmd, { env });
  if (!r.success) throw Error("command failed");
  return r.stdout.toString().trim();
}
function trusted(fd: number, exe: string) {
  try {
    const pid = peerPid(fd);
    return (
      !!pid &&
      fs.realpathSync(output(["/bin/ps", "-o", "comm=", "-p", String(pid)])) ===
        fs.realpathSync(exe)
    );
  } catch {
    return false;
  }
}
const matches = (host: string, site: string) =>
  host === site || host.endsWith("." + site);
export function siteAllowed(origin: string, sites: string[]) {
  const host =
    typeof origin === "string" &&
    origin.match(/^https:\/\/([A-Za-z0-9.-]+)(?:\/.*)?$/)?.[1];
  return host && sites.some((s) => matches(host, s)) ? host : null;
}
export const validRp = (rp: string, host: string, sites: string[]) =>
  typeof rp === "string" &&
  matches(host, rp) &&
  sites.some((s) => matches(rp, s));
const decode = (s: string) => Buffer.from(s, "base64url");
const hash = (s: string | Buffer) => createHash("sha256").update(s).digest();
export function credentialId(id: string) {
  if (id.startsWith("b64.")) return decode(id.slice(4));
  const hex = id.replaceAll("-", "");
  if (!/^[0-9a-f]{32}$/i.test(hex)) throw Error("invalid credential id");
  return Buffer.from(hex, "hex");
}
export function assertion(cred, origin: string, rp: string, challenge: string) {
  const data = Buffer.from(
    JSON.stringify({
      type: "webauthn.get",
      challenge,
      origin,
      crossOrigin: false,
    }),
  );
  // Bitwarden synchronizes credentials and the vault is read-only, so the counter stays zero.
  const auth = Buffer.concat([hash(rp), Buffer.from([0x1d, 0, 0, 0, 0])]);
  const key = createPrivateKey({
    key: decode(cred.keyValue),
    type: "pkcs8",
    format: "der",
  });
  if (key.asymmetricKeyType !== "ec")
    throw Error("unsupported passkey algorithm");
  const id = credentialId(cred.credentialId).toString("base64url");
  return {
    id,
    rawId: id,
    clientDataJSON: data.toString("base64url"),
    authenticatorData: auth.toString("base64url"),
    signature: sign("sha256", Buffer.concat([auth, hash(data)]), key).toString(
      "base64url",
    ),
    ...(cred.userHandle
      ? { userHandle: decode(cred.userHandle).toString("base64url") }
      : {}),
  };
}
export function passkeys(items: any[], rp: string, allow: string[]) {
  const ids = allow.map(decode);
  return items.flatMap((item) =>
    (item.login?.fido2Credentials ?? [])
      .filter(
        (c) =>
          c.rpId === rp &&
          (!ids.length ||
            ids.some((id) => id.equals(credentialId(c.credentialId)))),
      )
      .map((cred) => ({ item, cred, label: cred.userName || item.name })),
  );
}
class Vault {
  private session = "";
  private unlocked = 0;
  private synced = 0;
  constructor(
    private bw: string,
    private unlock: string[],
  ) {}
  run(...args: string[]) {
    return output([this.bw, ...args], {
      ...process.env,
      BW_SESSION: this.session,
      BW_NOINTERACTION: "true",
    });
  }
  logins(origin: string) {
    const now = Date.now();
    if (!this.session || now - this.unlocked > 43200000) {
      this.session = output(this.unlock);
      this.unlocked = now;
    }
    if (now - this.synced > 600000) {
      this.run("sync");
      this.synced = now;
    }
    return JSON.parse(this.run("list", "items", "--url", origin)).filter(
      (i) => i.type === 1,
    );
  }
  totp(id: string) {
    try {
      return this.run("get", "totp", id) || null;
    } catch {
      return null;
    }
  }
}
type Listener = (event: string, data: any) => void;
type Pending = {
  id: string;
  title: string;
  requester: string;
  origin: string;
  expires: number;
  labels: string[];
  finish: (choice: number | null | undefined) => void;
};
const escape = Bun.escapeHTML;
export class Approver {
  pending = new Map<string, Pending>();
  listeners = new Set<Listener>();
  constructor(
    private sites: string[],
    private requesters: string[],
    private base: string,
    private state: string,
    private user: number | string,
    private vault: Pick<Vault, "logins" | "totp">,
  ) {}
  private allowed(peer) {
    return (
      this.user != null &&
      peer?.UserProfile?.ID === this.user &&
      !peer.Node?.Tags?.length
    );
  }
  requester(peer) {
    const name = peer?.Node?.Name?.split(".")[0];
    return this.allowed(peer) && this.requesters.includes(name) ? name : null;
  }
  phone(peer) {
    return (
      this.allowed(peer) &&
      ["android", "ios"].includes(peer.Node?.Hostinfo?.OS?.toLowerCase())
    );
  }
  private log(entry: object) {
    const fd = fs.openSync(
      this.state + "/audit.jsonl",
      fs.constants.O_WRONLY |
        fs.constants.O_CREAT |
        fs.constants.O_APPEND |
        fs.constants.O_NOFOLLOW,
      0o600,
    );
    try {
      fs.writeSync(
        fd,
        JSON.stringify({ ...entry, ts: new Date().toISOString() }) + "\n",
      );
    } finally {
      fs.closeSync(fd);
    }
  }
  private event({ id, title, requester, origin, expires }: Pending) {
    return {
      id,
      title,
      body: requester + " → " + origin,
      url: this.base + "/a/" + id,
      expires,
    };
  }
  subscribe(listener: Listener) {
    this.listeners.add(listener);
    for (const p of this.pending.values()) listener("approval", this.event(p));
    return () => this.listeners.delete(listener);
  }
  async request(requester: string, body): Promise<[number, any]> {
    const { kind, origin, challenge } = body;
    const host = siteAllowed(origin, this.sites);
    if (!host || !["passkey", "password"].includes(kind)) {
      this.log({ event: "reject", requester, kind, origin, reason: "site" });
      return [403, { error: "site not allowed" }];
    }
    const rp = body.rpId || host,
      passkey = kind === "passkey";
    if (
      passkey &&
      (!validRp(rp, host, this.sites) ||
        !challenge ||
        typeof challenge !== "string")
    )
      return [400, { error: "bad rpId or challenge" }];
    const items = this.vault.logins(origin);
    const choices = passkey
      ? passkeys(items, rp, body.allowCredentials ?? [])
      : items
          .filter((i) => i.login?.password)
          .map((item) => ({ item, label: item.login.username || item.name }));
    if (!choices.length) return [404, { error: "no credential" }];
    if (this.pending.size >= 4) return [429, { error: "too many pending" }];
    const id = randomBytes(16).toString("base64url");
    this.log({ event: "request", id, requester, kind, origin });
    const choice = await new Promise<number | null | undefined>((resolve) => {
      const timer = setTimeout(() => finish(undefined), 90000);
      const finish = (value: number | null | undefined) => {
        if (!this.pending.delete(id)) return;
        clearTimeout(timer);
        resolve(value);
        for (const listener of this.listeners) listener("resolved", { id });
      };
      const p = {
        id,
        title: passkey ? "passkey でログイン" : "パスワードを入力",
        requester,
        origin,
        expires: Math.floor(Date.now() / 1000) + 90,
        labels: choices.map((c) => c.label),
        finish,
      };
      this.pending.set(id, p);
      for (const listener of this.listeners)
        listener("approval", this.event(p));
    });
    if (choice == null) {
      this.log({ event: "deny", id, timeout: choice === undefined });
      return [403, { error: "denied" }];
    }
    const chosen = choices[choice];
    this.log({ event: "approve", id, account: chosen.label });
    if (passkey) return [200, assertion(chosen.cred, origin, rp, challenge)];
    const login = chosen.item.login;
    return [
      200,
      {
        username: login.username || "",
        password: login.password,
        ...(login.totp ? { totp: this.vault.totp(chosen.item.id) } : {}),
      },
    ];
  }
  decide(id: string, choice: string) {
    const p = this.pending.get(id);
    if (!p || Date.now() >= p.expires * 1000) return false;
    if (choice === "deny") p.finish(null);
    else if (/^\d+$/.test(choice) && Number(choice) < p.labels.length)
      p.finish(Number(choice));
    else return false;
    return true;
  }
  page(id: string) {
    const p = this.pending.get(id);
    if (!p) return null;
    const buttons = p.labels
      .map(
        (label, n) =>
          `<button name="choice" value="${n}">${escape(label || "?")}</button>`,
      )
      .join("");
    return `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>認証要求</title><style>body{font:18px system-ui;margin:24px}button{display:block;width:100%;padding:16px;margin:12px 0;font-size:18px}.deny{background:#eee}code{font-size:20px;word-break:break-all}</style>
<h1>${escape(p.title)}</h1><p>要求元: <b>${escape(p.requester)}</b></p><p>サイト: <code>${escape(p.origin)}</code></p>
<form method="post">${buttons}<button class="deny" name="choice" value="deny">拒否</button></form>`;
  }
}
type State = { buffer: Buffer; done: boolean; cleanup?: () => void };
export function serve(
  unix: string,
  app: Approver,
  check: (fd: number) => boolean,
  whois: (ip: string) => any,
) {
  if (fs.lstatSync(unix, { throwIfNoEntry: false })?.isSocket())
    fs.unlinkSync(unix);
  // Bun's HTTP adapter hides the peer fd. Accept one bounded request per checked Unix connection.
  const server = Bun.listen<State>({
    unix,
    socket: {
      open(socket) {
        socket.data = { buffer: Buffer.alloc(0), done: false };
        socket.timeout(15);
      },
      close(socket) {
        socket.data.cleanup?.();
      },
      error(socket) {
        socket.terminate();
      },
      timeout(socket) {
        socket.terminate();
      },
      async data(socket, chunk) {
        const state = socket.data;
        if (state.done) return;
        function send(code: number, body: string, type = "application/json") {
          state.done = true;
          socket.end(
            `HTTP/1.1 ${code} Response\r\nConnection: close\r\nContent-Type: ${type}; charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`,
          );
        }
        try {
          state.buffer = Buffer.concat([state.buffer, chunk]);
          const split = state.buffer.indexOf("\r\n\r\n");
          if (split > 16384 || (split < 0 && state.buffer.length > 16384))
            return send(400, "{}");
          if (split < 0) return;
          const [line, ...headers] = state.buffer
            .subarray(0, split)
            .toString()
            .split("\r\n");
          const [method, path] = line.split(" ");
          const fields = new Headers();
          for (const header of headers) {
            const i = header.indexOf(":");
            if (i <= 0) return send(400, "{}");
            fields.append(header.slice(0, i), header.slice(i + 1).trim());
          }
          const len = fields.get("content-length") ?? "0";
          if (
            fields.has("transfer-encoding") ||
            !/^\d+$/.test(len) ||
            +len > 65536
          )
            return send(400, "{}");
          if (state.buffer.length < split + 4 + Number(len)) return;
          state.done = true;
          socket.timeout(0);
          const raw = state.buffer
            .subarray(split + 4, split + 4 + Number(len))
            .toString();
          if (!check(socket.fd)) return send(403, '{"error":"requester"}');
          const ip = fields.get("x-forwarded-for")?.split(",").at(-1)?.trim();
          let peer;
          try {
            if (ip && isIP(ip)) peer = whois(ip);
          } catch {}
          if (method === "POST" && path === "/v1/request") {
            const name = app.requester(peer);
            if (!name) return send(403, '{"error":"requester"}');
            const [status, out] = await app.request(name, JSON.parse(raw));
            return send(status, JSON.stringify(out));
          }
          if (!path.startsWith("/a/") && path !== "/v1/events")
            return send(404, "{}");
          if (!app.phone(peer)) return send(403, "forbidden", "text/plain");
          if (method === "GET" && path === "/v1/events") {
            socket.write(
              "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\n\r\n: ok\n\n",
            );
            const unsubscribe = app.subscribe((kind, data) =>
              socket.write(`event: ${kind}\ndata: ${JSON.stringify(data)}\n\n`),
            );
            const timer = setInterval(
              () => socket.write(": keepalive\n\n"),
              25000,
            );
            state.cleanup = () => {
              clearInterval(timer);
              unsubscribe();
            };
            return;
          }
          const id = path.slice(3);
          const page =
            method === "GET"
              ? app.page(id)
              : method === "POST" &&
                  app.decide(id, new URLSearchParams(raw).get("choice") ?? "")
                ? "<p>送信しました</p>"
                : null;
          send(page ? 200 : 410, page || "<p>期限切れです</p>", "text/html");
        } catch {
          send(500, '{"error":"request failed"}');
        }
      },
    },
  });
  fs.chmodSync(unix, 0o600);
  return server;
}
if (import.meta.main) {
  process.umask(0o077);
  const keys = [
    "socket",
    "base-url",
    "state-dir",
    "tailscale",
    "tailscaled",
    "bw",
    "site",
    "requester",
  ];
  const { values: v, positionals } = (() => {
    try {
      const result = parseArgs({
        allowPositionals: true,
        options: Object.fromEntries(
          keys.map((k) => [
            k,
            { type: "string", multiple: ["site", "requester"].includes(k) },
          ]),
        ),
      });
      if (keys.some((k) => !result.values[k]) || !result.positionals.length)
        throw Error("missing argument");
      return result;
    } catch {
      console.error(
        "usage: approver.ts",
        keys.map((k) => "--" + k + " VALUE").join(" "),
        "unlock ...",
      );
      process.exit(
        process.argv.some((s) => s === "-h" || s === "--help") ? 0 : 2,
      );
    }
  })();
  fs.mkdirSync(v["state-dir"], { recursive: true, mode: 0o700 });
  const status = JSON.parse(output([v.tailscale, "status", "--json"]));
  const app = new Approver(
    v.site,
    v.requester,
    v["base-url"],
    v["state-dir"],
    status.Self.UserID,
    new Vault(v.bw, positionals),
  );
  serve(
    v.socket,
    app,
    (fd) => trusted(fd, v.tailscaled),
    (ip) => JSON.parse(output([v.tailscale, "whois", "--json", ip])),
  );
}
