const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const { webcrypto } = require("node:crypto");
const cookieFactory = require("../edge-extension/cookies.js");
const cookieTools = cookieFactory.createScope("https://suite.example.test/softexpert");

async function run(firefox) {
const event = () => ({ listeners: [], addListener(fn) { this.listeners.push(fn); } });
const cookies = [{ name: "test", value: "fake", domain: cookieTools.HOST, path: "/", secure: true,
  httpOnly: true, session: true, hostOnly: true, sameSite: "strict" }];
const local = {}, session = {}, requests = [], timers = new Map();
let timerId = 0, reloads = 0, diskVersion = "1.2.0";
let siteUrl = "https://suite.example.test/softexpert", permissionGranted = false, available = true, reads = 0;
const messages = event();
const extensionId = firefox ? "sessao-softexpert@sesuite-webviewer.local" : "gapfabopabcfcmchliddpebbgfopfdoc";
const origin = firefox ? "moz-extension://test-origin/" : "chrome-extension://gapfabopabcfcmchliddpebbgfopfdoc/";
const chrome = {
  runtime: {
    id: extensionId, getURL: (path) => origin + path, getManifest: () => ({version: "1.2.0"}),
    reload: () => { reloads++; },
    onMessage: messages,
    connectNative: (name) => {
      assert.equal(name, "com.sesuite.webviewer.session");
      const port = { onMessage: event(), onDisconnect: event(), disconnect() { this.onDisconnect.listeners.forEach((fn) => fn()); },
        postMessage(payload) {
          requests.push(payload);
          // Mantém a primeira troca em andamento para exercitar um comando manual concorrente.
          queueMicrotask(() => port.onMessage.listeners.forEach((fn) => fn(!available ? {ok:false,error:"App indisponivel"} : payload.type === "hello" ? {ok:true,site:{base_url:siteUrl}} : { ok: true, cookies: payload.cookies,
            ack: String(requests.length), count: payload.cookies.length, initial: requests.length === 1 })));
        }
      };
      return port;
    }
  },
  storage: {
    local: { get: async (defaults) => ({ ...defaults, ...local }), set: async (value) => Object.assign(local, value) },
    session: { set: async (value) => Object.assign(session, value) }
  },
  cookies: { getAll: async (params) => {
    reads++;
    assert.equal(params.storeId, firefox ? "firefox-default" : "0");
    assert.equal(params.domain, new URL(siteUrl).hostname);
    return structuredClone(cookies);
  }, set: async () => { throw new Error("Escrita inesperada"); }, onChanged: event() },
  permissions: { contains: async ({origins}) => {
    assert.deepEqual([...origins], [cookieFactory.createScope(siteUrl).MATCH_PATTERN]);
    return permissionGranted;
  } },
  action: { setBadgeText: async () => {}, setBadgeBackgroundColor: async () => {} },
  tabs: { query: async () => [], reload: async () => {} },
  alarms: { onAlarm: event(), create: async () => {} }
};
if (firefox) chrome.runtime.getBrowserInfo = async () => ({name:"Firefox"});
const context = vm.createContext({ ...(firefox ? {browser:chrome} : {chrome}), crypto: webcrypto, console, URL, CookieBridge: cookieFactory,
  SESuiteBrowser: {id:firefox ? "firefox" : "chrome"},
  fetch: async (url, options) => {
    assert.equal(url, origin + "manifest.json");
    assert.equal(options.cache, "no-store");
    return { ok: true, json: async () => ({version: diskVersion}) };
  },
  importScripts: () => {}, setTimeout: (fn) => { timers.set(++timerId, fn); return timerId; },
  clearTimeout: (id) => timers.delete(id) });
vm.runInContext(fs.readFileSync(require.resolve("../edge-extension/background.js"), "utf8"), context);
const drain = () => new Promise((resolve) => setImmediate(resolve));
const send = (message) => new Promise((resolve) => {
  const handled = messages.listeners[0](message, { id: chrome.runtime.id, url: origin + "popup.html" }, resolve);
  assert.equal(handled, true);
});

  await drain();
  assert.equal(session.status.permissionRequired, true);
  assert.equal(reads, 0, "Nao le cookies antes da autorizacao");
  assert(requests.every((request) => request.type === "hello"));
  permissionGranted = true;
  await vm.runInContext("sync()", context);
  assert.equal(session.status.ok, true);
  const firstExchange = requests.find((request) => request.type === "exchange");
  assert.equal(firstExchange.cookies[0].httpOnly, true);
  assert.equal(firstExchange.origin, "https://suite.example.test");
  assert.equal(requests[0].browser.id, firefox ? "firefox" : "chrome");
  assert.equal(Object.keys(local).includes("cookies"), false);
  assert.equal(JSON.stringify(session).includes('"fake"'), false);
  const [manual] = await Promise.all([send({ type: "sync", mode: "edge" }), vm.runInContext("sync()", context)]);
  assert.equal(manual.ok, true);
  assert(requests.some((request) => request.mode === "edge"));
  assert(requests.filter((request) => request.type === "exchange").slice(1).every((request) => request.ack));
  assert.equal(messages.listeners[0]({ type: "sync" }, { id: "other", url: "https://example.com" }, () => {}), undefined);
  await send({ type: "enabled", enabled: false });
  assert.equal(local.enabled, false);
  assert.equal(session.status.enabled, false);
  const before = requests.length;
  await send({ type: "sync" });
  assert(requests.slice(before).every((request) => request.type === "hello" && !request.cookies));
  await send({ type: "enabled", enabled: true });
  assert.equal(session.status.ok, true);
  assert(requests.length > before);
  const readBeforeOffline = reads;
  available = false;
  await vm.runInContext("sync()", context);
  assert.equal(reads, readBeforeOffline, "App indisponivel nao permite leitura de cookies");
  available = true;
  siteUrl = "http://another.example.test:8080/custom";
  cookies[0].domain = "another.example.test";
  permissionGranted = false;
  await vm.runInContext("sync()", context);
  assert.equal(session.status.host, "another.example.test");
  assert.equal(session.status.permissionOrigin, "http://another.example.test/*");
  assert.equal(session.status.permissionRequired, true);
  assert.equal(reads, readBeforeOffline, "Trocar servidor exige nova autorizacao");
  permissionGranted = true;
  await vm.runInContext("sync()", context);
  assert.equal(requests.at(-1).origin, "http://another.example.test:8080");
  assert.equal(requests.at(-1).ack, null, "Nao reutiliza ack de outro servidor");
  assert.equal(reloads, 0);
  diskVersion = "1.3.0";
  await vm.runInContext("lastUpdateCheck = 0; reloadUpdatedFiles()", context);
  assert.equal(reloads, 1, "Atualizacao local deve recarregar a extensao");
  diskVersion = "../invalid";
  await vm.runInContext("lastUpdateCheck = 0; reloadUpdatedFiles()", context);
  assert.equal(reloads, 1, "Manifesto invalido nao deve disparar recarga");
  console.log(`${firefox ? "Firefox" : "Chromium"}: sincronização, comandos, pausa, identificação e mensagens validados.`);
}
run(false).then(() => run(true)).catch((error) => { console.error(error); process.exitCode = 1; });
