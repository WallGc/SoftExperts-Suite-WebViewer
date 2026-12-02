const assert = require("node:assert/strict");
const { createScope } = require("../edge-extension/cookies.js");
const { HOST, key, normalize, snapshot, details, apply } = createScope("https://suite.example.test/softexpert");
const { createHash } = require("node:crypto");
const manifest = require("../edge-extension/manifest.json");
const identity = require("../edge-extension/identity.json");
const cookie = (value, name = "session") => ({ name, value, domain: HOST, path: "/softexpert", secure: true,
  httpOnly: true, session: true, hostOnly: true, sameSite: "lax" });

(async () => {
  const id = createHash("sha256").update(Buffer.from(manifest.key, "base64")).digest("hex").slice(0, 32)
    .replace(/[0-9a-f]/g, (c) => String.fromCharCode(97 + parseInt(c, 16)));
  assert.equal(id, identity.id);
  assert.equal(manifest.host_permissions, undefined);
  assert.deepEqual(manifest.optional_host_permissions, ["https://*/*", "http://*/*"]);
  assert.throws(() => createScope("javascript:alert(1)"));
  assert.throws(() => createScope("https://user:pass@example.test/"));
  const other = createScope("http://other.example.test:8080/suite");
  assert.equal(other.ORIGIN, "http://other.example.test:8080");
  assert.equal(other.MATCH_PATTERN, "http://other.example.test/*");
  assert.throws(() => other.normalize(cookie("secret")));
  assert.throws(() => normalize({ ...cookie("secret"), domain: "example.com" }));
  assert.throws(() => normalize({ ...cookie("secret"), domain: ".example.test" }));
  assert.throws(() => normalize({ ...cookie("secret"), domain: "sub.suite.example.test" }));
  assert.throws(() => normalize({ ...cookie("secret"), partitionKey: {} }));
  assert.equal(details(normalize(cookie("a"))).domain, undefined);
  assert.equal(details(normalize(cookie("a"))).expirationDate, undefined);
  assert.equal(details(normalize(cookie("a"))).httpOnly, true);
  const persistent = normalize({ ...cookie("a"), hostOnly: false, session: false, expirationDate: 2000000000 });
  assert.equal(details(persistent).domain, `.${HOST}`);
  assert.equal(details(persistent).expirationDate, 2000000000);
  let jar = snapshot([cookie("old"), cookie("keep", "route")]);
  const writes = [];
  const api = {
    getAll: async () => structuredClone(jar),
    set: async (value) => {
      writes.push(value);
      const next = normalize({ ...value, domain: value.domain || HOST, hostOnly: !value.domain,
        session: value.expirationDate === undefined });
      jar = jar.filter((c) => key(c) !== key(next));
      if (next.session || next.expirationDate > Date.now() / 1000) jar.push(next);
      return next;
    }
  };
  const before = structuredClone(jar);
  assert.equal(await apply(api, [cookie("new")], before), 2);
  assert.deepEqual(snapshot(jar), snapshot([cookie("new")]));
  assert.equal(writes.find((c) => c.name === "route").expirationDate, 1);
  jar = snapshot([cookie("newer-http-response")]);
  assert.equal(await apply(api, [cookie("stale-copy")], [cookie("old")]), 0);
  assert.equal(jar[0].value, "newer-http-response");
  assert.equal(await apply(api, [], structuredClone(jar)), 1);
  assert.equal(jar.length, 0);
  console.log("Verificações da extensão passaram.");
})().catch((error) => { console.error(error); process.exitCode = 1; });
