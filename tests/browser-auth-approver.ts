import * as ap from "../modules/programs/browser-auth/approver.ts";
import * as fs from "node:fs";
import assert from "node:assert/strict";
import {
  generateKeyPairSync,
  randomUUID,
  createHash,
  verify,
} from "node:crypto";
const { privateKey, publicKey } = generateKeyPairSync("ec", {
  namedCurve: "prime256v1",
});
const cred = {
  credentialId: randomUUID(),
  rpId: "github.com",
  keyValue: privateKey
    .export({ type: "pkcs8", format: "der" })
    .toString("base64url"),
  userHandle: Buffer.from("user-1").toString("base64url"),
  userName: "hikae",
};
const items = [
  {
    id: "i1",
    name: "GitHub",
    login: { username: "hikae", password: "pw", fido2Credentials: [cred] },
  },
  {
    id: "i2",
    name: "Other",
    login: {
      username: "x",
      password: "y",
      fido2Credentials: [{ ...cred, rpId: "evil.com" }],
    },
  },
];
const origin = "https://github.com",
  rp = "github.com",
  challenge = "Y2hhbA",
  sites = [rp];
const a = ap.assertion(cred, origin, rp, challenge);
const auth = Buffer.from(a.authenticatorData, "base64url"),
  client = Buffer.from(a.clientDataJSON, "base64url");
const hash = (s: string | Buffer) => createHash("sha256").update(s).digest();
assert.deepEqual(
  auth,
  Buffer.concat([hash(rp), Buffer.from([29, 0, 0, 0, 0])]),
);
assert.deepEqual(JSON.parse(client.toString()), {
  type: "webauthn.get",
  challenge,
  origin,
  crossOrigin: false,
});
assert(
  verify(
    "sha256",
    Buffer.concat([auth, hash(client)]),
    publicKey,
    Buffer.from(a.signature, "base64url"),
  ),
);
assert.equal(
  Buffer.from(a.rawId, "base64url").toString("hex"),
  cred.credentialId.replaceAll("-", ""),
);
assert.equal(Buffer.from(a.userHandle, "base64url").toString(), "user-1");
assert.deepEqual(ap.credentialId("b64.AQI"), Buffer.from([1, 2]));
for (const host of [rp, "gist.github.com"])
  assert.equal(ap.siteAllowed("https://" + host, sites), host);
for (const url of [
  "http://github.com",
  "https://evilgithub.com",
  origin + ":8443",
  "https://evil@x.github.com",
])
  assert.equal(ap.siteAllowed(url, sites), null);
assert(ap.validRp(rp, "gist.github.com", sites));
for (const id of ["gist.github.com", "com"]) assert(!ap.validRp(id, rp, sites));
assert.deepEqual(
  ap.passkeys(items, rp, []).map((p) => p.cred),
  [cred],
);
assert.deepEqual(ap.passkeys(items, rp, ["b3RoZXI"]), []);
const tmp = fs.mkdtempSync("/tmp/approver-");
const peer = (Name: string, OS: string, ID = 42, Tags: string[] = []) => ({
  Node: { Name, Hostinfo: { OS }, Tags },
  UserProfile: { ID },
});
const studio = peer("mac-studio.ts.net", "macOS"),
  phone = peer("phone.ts.net", "android"),
  tagged = peer("mac-studio.ts.net", "linux", 42, ["tag:untrusted-dev"]);
const app = new ap.Approver(sites, ["mac-studio"], "https://air", tmp, 42, {
  logins: () => items,
  totp: () => null,
});
assert.equal(app.requester(studio), "mac-studio");
assert(!app.requester(tagged) && !app.requester(phone));
assert(
  app.phone(phone) && !app.phone(studio) && !app.phone(peer("phone", "ios", 7)),
);
const request = (body) => app.request("mac-studio", body);
const bad = { kind: "password", origin: "https://evil.com" };
assert.equal((await request(bad))[0], 403);
const password = { kind: "password", origin },
  passkey = { kind: "passkey", origin, challenge, rpId: rp };
async function approve(body, choice: string) {
  const result = request(body);
  const events: any[] = [];
  const off = app.subscribe((kind, data) => events.push({ kind, ...data }));
  const [event] = events;
  assert.equal(event.kind, "approval");
  assert.equal(event.body, "mac-studio → " + origin);
  assert(event.expires > Date.now() / 1000);
  assert.equal(event.url, "https://air/a/" + event.id);
  assert(app.page(event.id)?.includes(rp));
  assert(!app.decide(event.id, "9"));
  assert(app.decide(event.id, choice));
  assert(!app.decide(event.id, choice));
  assert.equal(events[1].kind, "resolved");
  off();
  return result;
}
assert.deepEqual(await approve(password, "0"), [
  200,
  { username: "hikae", password: "pw" },
]);
assert.equal((await approve(password, "deny"))[0], 403);
const [status, out] = await approve(passkey, "0");
assert.equal(status, 200);
assert.equal(out.rawId, a.rawId);
assert.equal((await request({ ...passkey, rpId: "evil.com" }))[0], 400);
assert(!fs.readFileSync(tmp + "/audit.jsonl", "utf8").includes('"pw"'));
assert.equal(fs.statSync(tmp + "/audit.jsonl").mode & 0o777, 0o600);
app.subscribe(() => assert.fail("unexpected replay"))();
const unix = tmp + "/a.sock",
  source = "100.64.0.1",
  mobile = "100.64.0.2";
let allowed = false,
  pid: number | null = null;
const server = ap.serve(
  unix,
  app,
  (fd) => {
    pid = ap.peerPid(fd);
    return allowed;
  },
  (ip) => (ip === source ? studio : ip === mobile ? phone : null),
);
async function call(method: string, url: string, xff: string, body?: string) {
  const res = await fetch("http://localhost" + url, {
    unix,
    method,
    headers: { "X-Forwarded-For": xff },
    body,
    signal: AbortSignal.timeout(3000),
  });
  await res.text();
  return res.status;
}
try {
  assert.equal(fs.statSync(unix).mode & 0o777, 0o600);
  for (const xff of [source, mobile, source + ", " + mobile]) {
    assert.equal(
      await call("POST", "/v1/request", xff, JSON.stringify(bad)),
      403,
    );
    assert.equal(await call("GET", "/v1/events", xff), 403);
    assert.equal(await call("GET", "/a/x", xff), 403);
    assert.equal(await call("POST", "/a/x", xff, "choice=0"), 403);
  }
  assert.equal(pid, process.pid);
  allowed = true;
  const pending = Promise.withResolvers<string>();
  const unsubscribe = app.subscribe((kind, data) => {
    if (kind === "approval") pending.resolve(data.id);
  });
  const response = fetch("http://localhost/v1/request", {
    unix,
    method: "POST",
    headers: { "X-Forwarded-For": source },
    body: JSON.stringify(password),
    signal: AbortSignal.timeout(3000),
  });
  const id = await Promise.race([
    pending.promise,
    response.then(() => {
      throw Error("request finished without approval");
    }),
  ]);
  unsubscribe();
  assert.equal(await call("GET", "/a/" + id, mobile), 200);
  assert.equal(await call("POST", "/a/" + id, source, "choice=0"), 403);
  assert.equal(await call("POST", "/a/" + id, mobile, "choice=0"), 200);
  assert.deepEqual(await (await response).json(), {
    username: "hikae",
    password: "pw",
  });
  assert.equal(await call("POST", "/a/" + id, mobile, "choice=0"), 410);
  for (const ip of [source, mobile])
    assert.equal(
      await call("POST", "/v1/request", ip, JSON.stringify(bad)),
      403,
    );
  assert.equal(await call("GET", "/a/x", mobile), 410);
  assert.equal(await call("GET", "/a/x", source), 403);
  assert.equal(await call("GET", "/a/x", mobile + ", " + source), 403);
  assert.equal(await call("GET", "/a/x", source + ", " + mobile), 410);
} finally {
  server.stop(true);
  fs.rmSync(tmp, { recursive: true });
}
