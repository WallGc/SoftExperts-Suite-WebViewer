if (typeof importScripts === "function") importScripts("browser-config.js", "cookies.js");
const api = globalThis.browser || globalThis.chrome;
const STORE_ID = api.runtime.getBrowserInfo ? "firefox-default" : "0";
const browserInfo = { ...(globalThis.SESuiteBrowser || { id: "chromium" }), version: api.runtime.getManifest().version };

const NATIVE_HOST = "com.sesuite.webviewer.session";
let port = null, pending = null, enabled = true, client = null, running = false, timer = null, ack = null;
let syncTask = null;
let cookieScope = null;
let lastUpdateCheck = 0;
async function reloadUpdatedFiles() {
  if (Date.now() - lastUpdateCheck < 60000) return;
  lastUpdateCheck = Date.now();
  try {
    const response = await fetch(api.runtime.getURL("manifest.json"), { cache: "no-store" });
    const manifest = await response.json();
    if (response.ok && /^\d+\.\d+\.\d+$/.test(manifest.version) && manifest.version !== browserInfo.version) {
      api.runtime.reload();
    }
  } catch (_) { /* sem arquivo novo: continua usando a versao carregada */ }
}
let status = { ok: false, message: "Conectando ao aplicativo..." };
const initialized = api.storage.local.get({ enabled: true, client: null }).then(async (saved) => {
  enabled = saved.enabled;
  client = saved.client || crypto.randomUUID();
  if (!saved.client) await api.storage.local.set({ client });
});

async function setStatus(next) {
  status = { ...next, enabled, host: cookieScope?.HOST, origin: cookieScope?.ORIGIN,
    permissionOrigin: cookieScope?.MATCH_PATTERN, updated: new Date().toISOString() };
  await api.storage.session?.set({ status });
  await api.action.setBadgeText({ text: enabled ? (status.ok ? "ON" : "!") : "" });
  await api.action.setBadgeBackgroundColor({ color: status.ok ? "#167245" : "#a64714" });
}

function disconnect() {
  const previous = port;
  port = null;
  previous?.disconnect();
  if (pending) { pending.reject(new Error("Conexão local interrompida.")); pending = null; }
}

function request(payload) {
  return new Promise((resolve, reject) => {
    try {
      if (!port) {
        const connection = api.runtime.connectNative(NATIVE_HOST);
        port = connection;
        connection.onMessage.addListener((response) => {
          if (connection === port && pending) { const call = pending; pending = null; call.resolve(response); }
        });
        connection.onDisconnect.addListener(() => {
          const error = api.runtime.lastError;
          if (connection !== port) return;
          port = null;
          const call = pending; pending = null;
          call?.reject(new Error(error ? "Abra Opções > Extensão do navegador no app e prepare a instalação." : "Conexão local encerrada."));
        });
      }
      const timeout = setTimeout(() => { disconnect(); reject(new Error("O aplicativo não respondeu. Tente novamente.")); }, 15000);
      pending = {
        resolve: (value) => { clearTimeout(timeout); resolve(value); },
        reject: (error) => { clearTimeout(timeout); reject(error); }
      };
      port.postMessage(payload);
    } catch (error) {
      const call = pending; pending = null;
      if (call) call.reject(error); else reject(error);
    }
  });
}

async function refreshLoginTabs() {
  const tabs = await api.tabs.query({ url: cookieScope.MATCH_PATTERN });
  for (const tab of tabs) {
    try {
      if (new URL(tab.url).origin === cookieScope.ORIGIN &&
          new URL(tab.url).pathname === new URL(`${cookieScope.BASE_URL}/login`).pathname) await api.tabs.reload(tab.id);
    } catch (_) { /* guia fechada durante a sincronização */ }
  }
}

function sync(mode) {
  if (syncTask) return mode ? syncTask.then(() => sync(mode)) : syncTask;
  syncTask = performSync(mode).finally(() => { syncTask = null; });
  return syncTask;
}

async function performSync(mode) {
  await initialized;
  await reloadUpdatedFiles();
  running = true;
  try {
    // Descobre o servidor pelo canal nativo antes de acessar qualquer cookie.
    const hello = await request({ type: "hello", client, browser: browserInfo, enabled });
    if (!hello?.ok) throw new Error(hello?.error || "Aplicativo indisponível.");
    const scope = CookieBridge.createScope(hello.site?.base_url);
    if (cookieScope?.BASE_URL !== scope.BASE_URL) ack = null;
    cookieScope = scope;
    if (!enabled) {
      await setStatus({ ok: true, message: "Extensão conectada. Sincronização pausada." });
      return status;
    }
    if (!await api.permissions.contains({ origins: [cookieScope.MATCH_PATTERN] })) {
      await setStatus({ ok: false, permissionRequired: true, message: `Autorize o acesso a ${cookieScope.HOST} para sincronizar.` });
      return status;
    }
    const cookies = await cookieScope.read(api.cookies, STORE_ID);
    const response = await request({ type: "exchange", client, cookies, mode, ack, browser: browserInfo,
      enabled: true, origin: cookieScope.ORIGIN });
    if (!enabled) throw new Error("Sincronização desativada.");
    if (!response?.ok) throw new Error(response?.error || "Não foi possível sincronizar a sessão.");
    const changed = await cookieScope.apply(api.cookies, response.cookies, cookies, STORE_ID);
    ack = response.ack;
    if (changed && (response.initial || mode === "app")) await refreshLoginTabs().catch(() => {});
    await setStatus({ ok: true, count: response.count, message: "Sessão sincronizada com o aplicativo." });
  } catch (error) {
    await setStatus({ ok: false, message: error.message || "Falha na sincronização." });
  } finally {
    running = false;
  }
  return status;
}

function schedule(delay = 2000) {
  clearTimeout(timer);
  timer = setTimeout(async () => { await sync(); schedule(status.ok && enabled ? 2000 : 5000); }, delay);
}

api.runtime.onMessage.addListener((message, sender, reply) => {
  if (sender.id !== api.runtime.id || !sender.url?.startsWith(api.runtime.getURL(""))) return;
  (async () => {
    await initialized;
    if (message.type === "status") return sync();
    if (message.type === "enabled") {
      enabled = !!message.enabled;
      await api.storage.local.set({ enabled });
      if (!enabled) { disconnect(); if (syncTask) await syncTask; }
      await sync(); schedule();
      return status;
    }
    if (message.type === "sync" && [undefined, "edge", "app"].includes(message.mode)) {
      const result = await sync(message.mode); schedule(); return result;
    }
    return { ok: false, message: "Operação inválida." };
  })().then(reply, () => reply({ ok: false, message: "Não foi possível acessar a integração." }));
  return true;
});

api.cookies.onChanged.addListener(({ cookie }) => {
  if (cookieScope && cookie.domain.replace(/^\./, "").toLowerCase() === cookieScope.HOST && enabled && !running) schedule(300);
});
api.alarms.onAlarm.addListener((alarm) => { if (alarm.name === "session-sync") { sync().then(() => schedule()); } });
initialized.then(async () => {
  await api.alarms.create("session-sync", { periodInMinutes: 1 });
  await sync(); schedule();
});
