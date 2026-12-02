const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");

(async () => {
  const elements = Object.fromEntries(["status", "scope", "enabled", "authorize", "sync", "edge", "app"].map((id) => [id, { id, dataset: {} }]));
  const buttons = ["authorize", "sync", "edge", "app"].map((id) => elements[id]);
  let permissionGranted = false, userGesture = false, requested = null;
  const messages = [];
  const api = {
    runtime: { sendMessage: async (message) => {
      messages.push(message);
      return { ok: permissionGranted, enabled: true, message: "status", host: "suite.example.test",
        permissionRequired: !permissionGranted, permissionOrigin: "https://suite.example.test/*" };
    } },
    permissions: { request: async ({origins}) => {
      assert.equal(userGesture, true, "Autorizacao deve partir diretamente do clique");
      requested = [...origins];
      permissionGranted = true;
      return true;
    } }
  };
  const context = vm.createContext({ chrome: api, document: {
    getElementById: (id) => elements[id], querySelectorAll: () => buttons
  } });
  vm.runInContext(fs.readFileSync(require.resolve("../edge-extension/popup.js"), "utf8"), context);
  const drain = () => new Promise((resolve) => setImmediate(resolve));
  await drain();
  assert.equal(elements.authorize.hidden, false);
  assert.equal(elements.sync.disabled, true);
  assert.equal(requested, null, "Nao solicita permissoes automaticamente");
  userGesture = true;
  elements.authorize.onclick();
  userGesture = false;
  await drain();
  assert.deepEqual(requested, ["https://suite.example.test/*"]);
  assert.equal(elements.authorize.hidden, true);
  assert.equal(elements.sync.disabled, false);
  assert(messages.some((message) => message.type === "sync"));
  console.log("Popup: autorizacao por clique, escopo exato e inicio da sincronizacao validados.");
})().catch((error) => { console.error(error); process.exitCode = 1; });
