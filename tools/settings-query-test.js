
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");

const html = fs.readFileSync(require.resolve("../lib/viewer/settings.html"), "utf8");
const source = fs.readFileSync(require.resolve("../lib/viewer/settings.js"), "utf8");
const integration = source.slice(source.indexOf("  // Local connection status only."), source.indexOf("  // ------------------------------------------------------------ início"));

async function disconnect(client, { focusDrops = false, navigate = false } = {}) {
  const focusListeners = new Set();
  const document = {
    body: {},
    addEventListener(type, listener) { assert.equal(type, "focusin"); focusListeners.add(listener); },
    removeEventListener(type, listener) { assert.equal(type, "focusin"); focusListeners.delete(listener); },
  };
  document.activeElement = document.body;

  class Element {
    dataset = {};
    hidden = false;
    #disabled = false;
    get disabled() { return this.#disabled; }
    set disabled(value) {
      this.#disabled = value;
      if (value && focusDrops && document.activeElement === this) document.activeElement = document.body;
    }
    focus() {
      assert(!this.disabled && !this.hidden, "Focus requires an enabled, visible control.");
      document.activeElement = this;
      for (const listener of focusListeners) listener({ target: this });
    }
    setAttribute() {}
    removeAttribute() {}
  }

  const elements = Object.fromEntries([...html.matchAll(/\bid="([^"]+)"/g)].map((match) => [match[1], new Element()]));
  function $(id) {
    assert(elements[id], "Missing settings control: " + id);
    return elements[id];
  }
  $("ai-clients").querySelectorAll = () => Object.entries(elements)
    .filter(([id]) => /^ai-(claude|chatgpt|openbot)-(connect|disconnect|restart)$/.test(id))
    .map(([, element]) => element);
  const clients = ["claude", "chatgpt", "openbot"].map((id) => ({ id, configured: true, connected: false }));
  const status = () => ({ clients });
  let finish;
  const context = vm.createContext({
    $, document,
    ai: async (action, extra) => {
      if (action === "status") return status();
      assert.equal(action, "disconnect");
      assert.equal(extra.client, client);
      await new Promise((resolve) => { finish = resolve; });
      clients.find(({ id }) => id === client).configured = false;
      return { ...status(), message: "Acesso revogado." };
    },
    say: (element, text) => { element.textContent = text; },
    setInterval() {},
  });
  vm.runInContext(integration, context);
  await vm.runInContext("refreshAI()", context);

  const button = $("ai-" + client + "-disconnect");
  button.focus();
  const operation = button.onclick();
  if (navigate) {
    $("ai-test").focus();
    // Tabbing out of the document can make activeElement point at body again.
    document.activeElement = document.body;
  }
  finish();
  await operation;

  assert(button.disabled);
  assert.equal($("ai-" + client + "-state").textContent, "Desconectado");
  assert.equal(document.activeElement, navigate ? document.body : $("ai-" + client + "-connect"));
  assert.equal(focusListeners.size, 0, "Focus tracking must end with the operation.");
}

(async () => {
  for (const client of ["claude", "chatgpt", "openbot"]) {
    await disconnect(client);
    await disconnect(client, { focusDrops: true });
    await disconnect(client, { focusDrops: true, navigate: true });
  }
  console.log("Configurações: 9 cenários de foco ao desconectar aprovados.");
})().catch((error) => { console.error(error); process.exitCode = 1; });
