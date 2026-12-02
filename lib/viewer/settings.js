(() => {
  const $ = (id) => document.getElementById(id);
  const SECTIONS = ["geral", "extensao", "aplicativo"];
  let nextRequest = 0, status = {}, selected = null, polling = false;
  const pending = new Map();

  // Pedido ao app com resposta associada pelo número da requisição.
  function request(type, action, extra = {}) {
    return new Promise((resolve, reject) => {
      const id = ++nextRequest;
      const timeout = setTimeout(() => { pending.delete(id); reject(new Error("O aplicativo não respondeu. Tente novamente.")); }, 20000);
      pending.set(id, { resolve, reject, timeout });
      window.chrome.webview.postMessage({ type, action, request: id, ...extra });
    });
  }
  const settings = (action, extra) => request("settings", action, extra);
  const extensions = (action, extra) => request("extensions", action, extra);
  function say(el, text, kind = "") { el.textContent = text; el.className = "msg" + (kind ? " " + kind : ""); }

  window.chrome.webview.addEventListener("message", ({ data }) => {
    if (data?.type === "settings_section") { show(data.section); return; }
    if (data?.type !== "settings" && data?.type !== "extensions") return;
    const call = pending.get(data.request); if (!call) return;
    clearTimeout(call.timeout); pending.delete(data.request);
    data.ok ? call.resolve(data) : call.reject(new Error(data.error || "Não foi possível concluir a operação."));
  });

  // ------------------------------------------------------------ navegação entre seções
  function show(section) {
    if (!SECTIONS.includes(section)) section = "geral";
    document.querySelectorAll("main section").forEach((el) => { el.hidden = el.dataset.section !== section; });
    document.querySelectorAll("nav a").forEach((a) => {
      if (a.dataset.section === section) a.setAttribute("aria-current", "page"); else a.removeAttribute("aria-current");
    });
    if (location.hash !== "#" + section) history.replaceState(null, "", "#" + section);
    if (section === "extensao") checkExtensions();
  }
  document.querySelectorAll("nav a").forEach((a) => a.addEventListener("click", (e) => { e.preventDefault(); show(a.dataset.section); }));

  // ------------------------------------------------------------ geral / aplicativo
  function render(next) {
    status = next || status;
    $("version").textContent = status.version ? `Versão ${status.version}` : "";
    if (document.activeElement !== $("site-url")) $("site-url").value = status.base_url || "";
    if (status.site_error) say($("site-msg"), status.site_error, "error");
    document.querySelectorAll("input[name=mode]").forEach((input) => { input.checked = input.value === status.mode; });
    $("auto-update").checked = !!status.check_updates;
    $("auto-update").disabled = !!status.check_updates_locked || !status.installed;
    $("update-now").disabled = !status.installed;
    $("update-hint").textContent = !status.installed ? "Disponível na versão instalada do aplicativo."
      : status.check_updates_locked ? "Desativado pelo config.json (\"Check Updates\": false)." : "";
    $("folder-path").textContent = status.folder || "";
    renderExtensionBanner(status.extension_ready);
  }

  $("site-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    $("site-save").disabled = true; say($("site-msg"), "Salvando endereço...");
    try {
      const result = await settings("save_site", { url: $("site-url").value });
      render(result.status);
      $("site-url").value = result.status.base_url || $("site-url").value;
      say($("site-msg"), result.restart
        ? "Endereço salvo. Feche todas as janelas do aplicativo e abra novamente para usar o novo servidor."
        : "Endereço salvo.", "ok");
    } catch (error) { say($("site-msg"), error.message, "error"); }
    finally { $("site-save").disabled = false; }
  });

  document.querySelectorAll("input[name=mode]").forEach((input) => input.addEventListener("change", async () => {
    try { render((await settings("set_mode", { mode: input.value })).status); } catch (_) { render(); }
  }));

  $("auto-update").addEventListener("change", async () => {
    try { render((await settings("set_check_updates", { value: $("auto-update").checked })).status); }
    catch (error) { say($("update-msg"), error.message, "error"); render(); }
  });
  $("update-now").addEventListener("click", async () => {
    $("update-now").disabled = true;
    try { await settings("check_updates_now"); say($("update-msg"), "Verificando... o resultado aparece em uma mensagem do Windows."); }
    catch (error) { say($("update-msg"), error.message, "error"); }
    finally { setTimeout(() => { $("update-now").disabled = !status.installed; }, 4000); }
  });
  $("open-folder").addEventListener("click", () => settings("open_app_folder").catch(() => {}));
  $("clear-permissions").addEventListener("click", async () => {
    try {
      const result = await settings("clear_permissions");
      say($("perm-msg"), result.cleared ? `${result.cleared} permissão(ões) apagada(s).` : "Não havia permissões salvas.", "ok");
    } catch (error) { say($("perm-msg"), error.message, "error"); }
  });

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
    if (polling) return;
    polling = true;
    try {
      const result = await extensions("status", { refresh });
      renderBrowsers(result.browsers);
      say($("ext-msg"), refresh ? "Verificação concluída." : "");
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

  // ------------------------------------------------------------ início
  settings("status").then((result) => render(result)).catch((error) => say($("site-msg"), error.message, "error"));
  show(location.hash.slice(1));
})();
