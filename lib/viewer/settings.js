(() => {
  const $ = (id) => document.getElementById(id);
  const SECTIONS = ["geral", "atalhos", "extensao", "ia", "aplicativo"];
  let nextRequest = 0, status = {}, selected = null, polling = false;
  const pending = new Map();

  // Pedido ao app com resposta associada pelo número da requisição.
  function request(type, action, extra = {}) {
    return new Promise((resolve, reject) => {
      const id = ++nextRequest;
      const timeout = setTimeout(() => { pending.delete(id); reject(new Error("O aplicativo não respondeu. Tente novamente.")); }, type === "ai" ? 180000 : 20000);
      pending.set(id, { resolve, reject, timeout });
      window.chrome.webview.postMessage({ type, action, request: id, ...extra });
    });
  }
  const settings = (action, extra) => request("settings", action, extra);
  const extensions = (action, extra) => request("extensions", action, extra);
  const ai = async (action, extra) => (await request("ai", action, extra)).result;
  function say(el, text, kind = "") { el.textContent = text; el.className = "msg" + (kind ? " " + kind : ""); }

  window.chrome.webview.addEventListener("message", ({ data }) => {
    if (data?.type === "update_status") { renderUpdate(data.update); return; }
    if (data?.type === "settings_section") { show(data.section); return; }
    if (!["settings", "extensions", "ai"].includes(data?.type)) return;
    const call = pending.get(data.request); if (!call) return;
    clearTimeout(call.timeout); pending.delete(data.request);
    data.ok ? call.resolve(data) : call.reject(new Error(data.error || "Não foi possível concluir a operação."));
  });

  // ------------------------------------------------------------ navegação entre seções
  function show(section) {
    if (!SECTIONS.includes(section)) section = "geral";
    document.querySelectorAll("main section").forEach((el) => { el.hidden = el.dataset.section !== section; });
    document.querySelector("main").scrollTop = 0;
    document.querySelectorAll("nav a").forEach((a) => {
      if (a.dataset.section === section) a.setAttribute("aria-current", "page"); else a.removeAttribute("aria-current");
    });
    if (location.hash !== "#" + section) history.replaceState(null, "", "#" + section);
    if (section === "extensao") checkExtensions();
    if (section === "ia") refreshAI();
  }
  document.querySelectorAll("nav a").forEach((a) => a.addEventListener("click", (event) => {
    event.preventDefault();
    show(a.dataset.section);
    const heading = $(a.dataset.section).querySelector("h2");
    heading.tabIndex = -1;
    heading.focus({ preventScroll: true });
  }));

  // ------------------------------------------------------------ geral / aplicativo
  function render(next) {
    status = next || status;
    $("version").textContent = status.version ? `Versão ${status.version}` : "";
    if (document.activeElement !== $("site-url")) $("site-url").value = status.base_url || "";
    if (status.site_error) say($("site-msg"), status.site_error, "error");
    else if (status.suite_compatibility?.compatible) say($("site-msg"), status.suite_compatibility.message, "ok");
    document.querySelectorAll("input[name=mode]").forEach((input) => { input.checked = input.value === status.mode; });
    $("auto-update").checked = !!status.check_updates;
    $("auto-update").disabled = !!status.check_updates_locked || !status.installed;
    $("update-now").disabled = !status.installed;
    $("update-hint").textContent = !status.installed ? "Disponível na versão instalada do aplicativo."
      : status.check_updates_locked ? "Desativado pelo config.json (\"Check Updates\": false)." : "";
    renderUpdate(status.update);
    $("folder-path").textContent = status.folder || "";
    renderExtensionBanner(status.extension_ready);
    if (!navigationDirty) {
      navigationLinks = (status.shortcuts || []).map((link) => ({ ...link }));
      renderNavigation();
      $("capture-paths").value = (status.capture_paths || []).join("\n");
      $("secondary-paths").value = (status.secondary_paths || []).join("\n");
    }
  }

  $("site-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    $("site-save").disabled = true; say($("site-msg"), "Verificando se o servidor usa o SE Suite 3.0.x… Aguarde.");
    try {
      const result = await settings("save_site", { url: $("site-url").value });
      render(result.status);
      $("site-url").value = result.status.base_url || $("site-url").value;
      say($("site-msg"), result.restart
        ? "Endereço salvo. Para usar o novo servidor, clique com o botão direito no ícone do WebViewer na bandeja, escolha Sair e abra o aplicativo novamente."
        : result.compatibility?.message || "Endereço salvo.", "ok");
    } catch (error) { say($("site-msg"), error.message, "error"); }
    finally { $("site-save").disabled = false; }
  });

  document.querySelectorAll("input[name=mode]").forEach((input) => input.addEventListener("change", async () => {
    try { render((await settings("set_mode", { mode: input.value })).status); } catch (_) { render(); }
  }));

  function renderUpdate(update = {}) {
    status.update = update;
    $("update-now").disabled = !status.installed || !!update.busy;
    const available = update.status === "available" || (update.status === "error" && update.version);
    $("install-update").hidden = !available && !["installing", "downloading"].includes(update.status);
    $("install-update").disabled = !!update.busy;
    const messages = {
      available: `Versão ${update.version} disponível. Clique em Atualizar aplicativo para confirmar a instalação.`,
      checking: "Verificando atualizações…",
      installing: "Aguardando confirmação ou instalando a atualização…",
      downloading: "Baixando e instalando a atualização…",
      ready: `Versão ${update.version} instalada. Feche todas as janelas e abra novamente para usá-la.`,
      current: "Você está na versão mais recente.",
      error: update.error ? `Não foi possível atualizar: ${update.error}` : "Não foi possível verificar as atualizações. Tente novamente."
    };
    say($("update-msg"), messages[update.status] || "", update.status === "error" ? "error" : "");
  }
  $("install-update").onclick = async () => {
    $("install-update").disabled = true;
    try { await settings("install_update"); renderUpdate({ ...status.update, status: "installing", busy: true }); }
    catch (error) { say($("update-msg"), error.message, "error"); $("install-update").disabled = false; }
  };
  $("auto-update").addEventListener("change", async () => {
    try { render((await settings("set_check_updates", { value: $("auto-update").checked })).status); }
    catch (error) { say($("update-msg"), error.message, "error"); render(); }
  });
  $("update-now").addEventListener("click", async () => {
    $("update-now").disabled = true;
    try { await settings("check_updates_now"); renderUpdate({ ...status.update, status: "checking", busy: true }); }
    catch (error) { say($("update-msg"), error.message, "error"); }
    finally { $("update-now").disabled = !status.installed || !!status.update?.busy; }
  });
  $("open-folder").addEventListener("click", () => settings("open_app_folder").catch(() => {}));
  $("clear-permissions").addEventListener("click", async () => {
    try {
      const result = await settings("clear_permissions");
      say($("perm-msg"), result.cleared ? `${result.cleared} permissão(ões) apagada(s).` : "Não havia permissões salvas.", "ok");
    } catch (error) { say($("perm-msg"), error.message, "error"); }
  });

  let navigationLinks = [], navigationDirty = false;
  function renderNavigation() {
    $("shortcut-rows").replaceChildren(...navigationLinks.map((link, index) => {
      const row = document.createElement("div"); row.className = "shortcut-row";
      const number = document.createElement("span"); number.className = "shortcut-index"; number.textContent = index + 1;
      const label = document.createElement("input"); label.type = "text"; label.className = "shortcut-name"; label.value = link.label;
      label.setAttribute("aria-label", `Nome do atalho ${index + 1}`); label.placeholder = "Nome";
      label.oninput = () => { link.label = label.value; navigationDirty = true; };
      const url = document.createElement("input"); url.type = "text"; url.className = "shortcut-url"; url.value = link.url; url.spellcheck = false;
      url.setAttribute("aria-label", `Link do atalho ${index + 1}`); url.placeholder = "workspace?page=...";
      url.oninput = () => { link.url = url.value; navigationDirty = true; };
      row.append(number, label, url);
      const actions = document.createElement("div"); actions.className = "shortcut-actions";
      [["↑", "Mover para cima", -1], ["↓", "Mover para baixo", 1], ["×", "Remover atalho", 0]].forEach(([text, title, delta]) => {
        const button = document.createElement("button"); button.type = "button";
        button.textContent = text; button.title = title; button.setAttribute("aria-label", `${title} ${index + 1}`);
        button.disabled = delta !== 0 && (index + delta < 0 || index + delta >= navigationLinks.length);
        button.onclick = () => {
          navigationDirty = true;
          if (!delta) navigationLinks.splice(index, 1);
          else [navigationLinks[index], navigationLinks[index + delta]] = [navigationLinks[index + delta], navigationLinks[index]];
          renderNavigation();
        };
        actions.appendChild(button);
      });
      row.appendChild(actions);
      return row;
    }));
    $("add-shortcut").disabled = navigationLinks.length >= 9;
  }
  $("add-shortcut").onclick = () => { navigationDirty = true; navigationLinks.push({ label: "", url: "" }); renderNavigation(); };
  ["capture-paths", "secondary-paths"].forEach((id) => $(id).oninput = () => { navigationDirty = true; });
  $("navigation-form").onsubmit = async (event) => {
    event.preventDefault(); $("save-navigation").disabled = true;
    const lines = (id) => $(id).value.split(/\r?\n/).map((line) => line.trim()).filter(Boolean);
    try {
      const result = await settings("save_navigation", { shortcuts: navigationLinks,
        capture_paths: lines("capture-paths"), secondary_paths: lines("secondary-paths") });
      navigationDirty = false; render(result.status);
      say($("navigation-msg"), "Atalhos e links salvos. As alterações já estão em uso.", "ok");
    } catch (error) { say($("navigation-msg"), error.message, "error"); }
    finally { $("save-navigation").disabled = false; }
  };

  // ------------------------------------------------------------ extensão do navegador
  const ICON_OK = '<svg width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m3.5 8.5 3 3 6-7"/></svg>';
  const ICON_WARN = '<svg width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" aria-hidden="true"><path d="M8 4.5v4.5M8 11.5v.2"/></svg>';
  function renderExtensionBanner(ready) {
    if (ready === undefined) return;
    $("ext-banner").classList.toggle("ok", !!ready);
    $("ext-icon").innerHTML = ready ? ICON_OK : ICON_WARN;
    $("ext-title").textContent = ready ? "Extensão configurada" : "Extensão não configurada";
    $("ext-text").textContent = ready
      ? "“Abrir no navegador” está disponível e leva a página com a sua sessão para o navegador."
      : "“Abrir no navegador” fica indisponível até a extensão ser instalada em um navegador. Escolha um navegador abaixo.";
    $("ext-badge").classList.toggle("ok", !!ready);
  }

  function showGuide(browser, installed) {
    selected = browser;
    $("guide").hidden = false;
    $("guide-title").textContent = `Instalar no ${browser.label}`;
    const steps = browser.firefox ? [
      "Abra about:debugging#/runtime/this-firefox.", "Clique em Carregar extensão temporária.",
      "Selecione o arquivo manifest.json indicado abaixo e confirme."
    ] : [
      `Abra ${browser.url}`, "Ative o Modo do desenvolvedor e clique em Carregar sem compactação.",
      "Selecione a pasta indicada abaixo. Se ela já estiver carregada, use Recarregar na extensão."
    ];
    $("steps").replaceChildren(...steps.map((text) => { const li = document.createElement("li"); li.textContent = text; return li; }));
    $("path").textContent = installed.path.replaceAll("/", "\\") + (browser.firefox ? "\\manifest.json" : "");
    $("continue").textContent = browser.firefox ? "Copiar caminho e abrir Firefox" : "Copiar caminho e abrir navegador";
    $("firefox-note").hidden = !browser.firefox;
    $("guide").scrollIntoView({ behavior: "smooth", block: "start" });
  }

  function renderBrowsers(browsers) {
    // Navegadores encontrados primeiro; os demais continuam disponíveis.
    const list = [...browsers].sort((a, b) => Number(b.detected) - Number(a.detected));
    $("browsers").replaceChildren(...list.map((browser) => {
      const card = document.createElement("article"); card.className = "browser";
      const title = document.createElement("h4"); title.textContent = browser.label;
      const state = document.createElement("span"); state.className = "state"; state.dataset.state = browser.state; state.textContent = browser.status;
      const info = document.createElement("small");
      info.textContent = (browser.detected ? "Encontrado neste computador" : "Não encontrado no local padrão") +
        (browser.host ? " · integração pronta" : "");
      const install = document.createElement("button");
      install.textContent = browser.state === "update" ? "Atualizar extensão" : ["connected", "paused", "installed"].includes(browser.state) ? "Reinstalar" : "Instalar extensão";
      if (!status.registry_allowed) { install.disabled = true; install.title = "Esta instalação foi feita sem registro; a extensão exige Native Messaging (HKCU)."; }
      install.addEventListener("click", async () => {
        install.disabled = true; say($("ext-msg"), `Preparando instalação para ${browser.label}...`);
        try {
          const result = await extensions("install", { browser: browser.id });
          showGuide(browser, result.installed); renderBrowsers(result.browsers);
          say($("ext-msg"), "Integração preparada. Conclua os passos indicados no navegador.", "ok");
        } catch (error) { say($("ext-msg"), error.message, "error"); install.disabled = false; }
      });
      card.append(title, state, info, install);
      return card;
    }));
    const ready = browsers.some((b) => b.host && ["connected", "paused", "update", "installed"].includes(b.state));
    status.extension_ready = ready;
    renderExtensionBanner(ready);
  }

  async function checkExtensions(refresh = false) {
    if (polling || (!refresh && $("browsers").contains(document.activeElement))) return;
    polling = true;
    if (refresh) {
      $("ext-msg").dataset.checking = "true";
      say($("ext-msg"), "Verificando instalação e conexão…");
    }
    try {
      const result = await extensions("status", { refresh });
      if (refresh || !$("browsers").contains(document.activeElement)) renderBrowsers(result.browsers);
      if (refresh || $("ext-msg").dataset.checking) say($("ext-msg"), refresh ? "Verificação concluída." : "");
      delete $("ext-msg").dataset.checking;
    } catch (error) { say($("ext-msg"), error.message, "error"); }
    finally { polling = false; }
  }
  $("ext-refresh").addEventListener("click", () => checkExtensions(true));
  $("continue").addEventListener("click", async () => {
    if (!selected) return;
    let copied = false;
    try { await navigator.clipboard.writeText($("path").textContent); copied = true; } catch (_) {}
    try {
      await extensions("open_browser", { browser: selected.id });
      say($("ext-msg"), copied ? "Caminho copiado. Cole-o na seleção da pasta ou do arquivo no navegador." : "Navegador aberto. Copie o caminho indicado acima.", "ok");
    } catch (error) { say($("ext-msg"), error.message + " Você também pode copiar o caminho manualmente.", "error"); }
  });
  $("folder").addEventListener("click", () => selected && extensions("open_folder", { browser: selected.id }).catch((error) => say($("ext-msg"), error.message, "error")));
  // Confirma a conexão sozinho enquanto a seção da extensão está aberta.
  setInterval(() => { if (!$("extensao").hidden) checkExtensions(); }, 3000);

  // Local connection status only. This never polls the Suite or prolongs its session.
  let aiBusy = false, aiStatusRequest, aiStatusLoaded = false, aiPathClient;
  const aiNames = { claude: "Claude", chatgpt: "ChatGPT", openbot: "OpenBot" };
  for (const client of Object.keys(aiNames)) {
    $("ai-" + client + "-connect").onclick = () => aiAction("connect", client);
    $("ai-" + client + "-disconnect").onclick = () => aiAction("disconnect", client);
  }
  $("ai-chatgpt-restart").onclick = () => aiAction("restart_chatgpt", "chatgpt");

  function renderAI(result) {
    if (result.session) say($("ai-session"), result.session.message || result.session.state, result.session.state === "active" ? "ok" : "");
    $("ai-runtime-note").hidden = !result.launcher_update_pending;
    $("ai-runtime-note").textContent = result.launcher_update_pending
      ? "Encerre as conexões MCP no ChatGPT e no OpenBot para atualizar o iniciador."
      : "";
    const registration = result.openbot_registration;
    $("ai-openbot").hidden = !registration;
    $("ai-openbot-registration").textContent = registration ? [
      "Nome: " + registration.name,
      "Transporte: " + registration.transport,
      "Comando: " + registration.command,
      "Argumentos (um por item):",
      ...registration.args,
      "Pasta de trabalho: " + registration.workingDirectory,
    ].join("\n") : "";

    if (aiPathClient !== "claude") {
      const chatgpt = result.clients.find((client) => client.id === "chatgpt");
      const path = $("ai-path");
      path.textContent = chatgpt?.configured ? (result.config_path || "") : "";
      path.hidden = !path.textContent;
    }
    for (const client of result.clients) {
      const { id, connected, configured } = client;
      const state = $("ai-" + id + "-state");
      state.textContent = connected ? "Conectado" : configured
        ? (id === "openbot" ? "Preparado · aguardando conexão MCP" : "Configurado · aguardando o aplicativo")
        : "Desconectado";
      state.dataset.state = connected ? "connected" : configured ? "prepared" : "disconnected";
      const connect = $("ai-" + id + "-connect");
      const label = id === "openbot" ? (configured ? "Preparar novamente" : "Preparar") : (configured ? "Reconfigurar" : "Conectar");
      if (connect.textContent !== label) connect.textContent = label;
      connect.setAttribute("aria-label", label + " " + aiNames[id]);
      connect.disabled = aiBusy;
      $("ai-" + id + "-disconnect").disabled = aiBusy || !configured;
      if (id === "chatgpt") {
        $("ai-chatgpt-restart").hidden = !configured;
        $("ai-chatgpt-restart").disabled = aiBusy;
      }
    }
  }
  async function refreshAI() {
    if (aiBusy) return;
    if (aiStatusRequest) return aiStatusRequest;
    aiStatusRequest = ai("status");
    if (!aiStatusLoaded) $("ai-clients").setAttribute("aria-busy", "true");
    try {
      const result = await aiStatusRequest;
      if (!aiBusy) {
        renderAI(result);
        if (!aiStatusLoaded) say($("ai-msg"), "");
        aiStatusLoaded = true;
      }
    } catch (error) {
      if (!aiBusy) say($("ai-msg"), error.message, "error");
    } finally {
      aiStatusRequest = null;
      $("ai-clients").removeAttribute("aria-busy");
    }
  }
  async function aiAction(action, client) {
    if (aiBusy) return;
    aiBusy = true;
    const buttons = [...$("ai-clients").querySelectorAll("button")];
    const disabled = buttons.map((button) => button.disabled);
    const focused = document.activeElement;
    const trackFocus = buttons.includes(focused);
    let focusMoved = false;
    const recordFocus = (event) => { if (event.target !== focused) focusMoved = true; };
    if (trackFocus) document.addEventListener("focusin", recordFocus);
    $("ai-clients").setAttribute("aria-busy", "true");
    buttons.forEach((button) => { button.disabled = true; });
    say($("ai-msg"), action === "connect" ? "Preparando conexão…" : action === "restart_chatgpt" ? "Reiniciando ChatGPT…" : "Desconectando…");
    try {
      const result = await ai(action, { client });
      say($("ai-msg"), result.message || "Concluído.", "ok");
      const path = $("ai-path");
      if (client !== "openbot") {
        aiPathClient = result.path ? client : undefined;
        path.textContent = result.path || "";
        path.hidden = !result.path;
      }
    } catch (error) {
      say($("ai-msg"), error.message, "error");
    } finally {
      // Discard a poll started before this action, then fetch the current state.
      if (aiStatusRequest) await aiStatusRequest.catch(() => {});
      aiBusy = false;
      buttons.forEach((button, i) => { button.disabled = disabled[i]; });
      $("ai-clients").removeAttribute("aria-busy");
      try {
        await refreshAI();
      } finally {
        if (trackFocus) document.removeEventListener("focusin", recordFocus);
      }
      const active = document.activeElement;
      if (trackFocus && !focusMoved && !$("ia").hidden && (active === focused || active === document.body)) {
        const fallback = $("ai-" + client + "-connect");
        (focused.disabled || focused.hidden ? fallback : focused).focus();
      }
    }
  }
  async function aiCall(tool, args = {}) {
    const result = await ai("call", { tool, arguments: args });
    if (!result.ok) throw new Error(result.error?.message || "Não foi possível concluir a consulta.");
    return result.data;
  }
  $("ai-test").onclick = async () => {
    $("ai-test").disabled = true; say($("ai-session"), "Verificando a sessão no servidor…");
    try { await aiCall("verificar_sessao", {}); await refreshAI(); }
    catch (error) { say($("ai-session"), error.message, "error"); }
    finally { $("ai-test").disabled = false; }
  };
  setInterval(() => { if (!$("ia").hidden) refreshAI(); }, 3000);

  // ------------------------------------------------------------ início
  settings("status").then((result) => render(result)).catch((error) => say($("site-msg"), error.message, "error"));
  show(location.hash.slice(1));
})();
