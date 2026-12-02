(() => {
  const $ = (id) => document.getElementById(id);
  let nextRequest = 0, selected = null, polling = false;
  const pending = new Map();
  function request(action, extra = {}) {
    return new Promise((resolve, reject) => {
      const id = ++nextRequest;
      const timeout = setTimeout(() => { pending.delete(id); reject(new Error("O aplicativo não respondeu. Tente novamente.")); }, 20000);
      pending.set(id, { resolve, reject, timeout });
      window.chrome.webview.postMessage({ type: "extensions", action, request: id, ...extra });
    });
  }
  function message(text, error = false) { $("message").textContent = text; $("message").classList.toggle("error", error); }
  function showGuide(browser, installed) {
    selected = browser;
    $("guide").hidden = false;
    $("guide-title").textContent = `Instalar no ${browser.label}`;
    const steps = browser.firefox ? [
      "Abra about:debugging#/runtime/this-firefox.", "Clique em Carregar extensão temporária.",
      "Selecione o arquivo manifest.json indicado abaixo e confirme a extensão."
    ] : [
      `Abra ${browser.url}`, "Ative Modo do desenvolvedor e clique em Carregar sem compactação.",
      "Selecione a pasta indicada abaixo. Se esta pasta já está carregada, basta usar Recarregar na extensão."
    ];
    $("steps").replaceChildren(...steps.map((text) => { const item = document.createElement("li"); item.textContent = text; return item; }));
    $("path").value = installed.path.replaceAll("/", "\\") + (browser.firefox ? "\\manifest.json" : "");
    $("continue").textContent = browser.firefox ? "Copiar arquivo e abrir Firefox" : "Copiar pasta e abrir navegador";
    $("firefox-note").hidden = !browser.firefox;
    $("guide").scrollIntoView({ behavior: "smooth", block: "start" });
  }
  function render(browsers) {
    $("browsers").replaceChildren(...browsers.map((browser) => {
      const card = document.createElement("article"); card.className = "card";
      const title = document.createElement("h2"); title.textContent = browser.label;
      const state = document.createElement("p"); state.className = "state"; state.dataset.state = browser.state; state.textContent = browser.status;
      const host = document.createElement("small"); host.textContent = browser.host ? "Integração local pronta" : "Integração local não preparada";
      const detected = document.createElement("small"); detected.textContent = browser.detected ? "Navegador encontrado neste computador" : "Navegador não encontrado no local padrão";
      const actions = document.createElement("div"); actions.className = "actions";
      const install = document.createElement("button"); install.textContent = browser.state === "update" ? "Atualizar extensão" : "Instalar extensão";
      install.onclick = async () => {
        install.disabled = true; message(`Preparando instalação para ${browser.label}...`);
        try {
          const result = await request("install", { browser: browser.id });
          showGuide(browser, result.installed); render(result.browsers);
          message("Integração preparada. Conclua os passos indicados no navegador.");
        } catch (error) { message(error.message, true); install.disabled = false; }
      };
      actions.append(install); card.append(title, state, host, detected, actions); return card;
    }));
  }
  async function check(refresh = false) {
    if (polling) return;
    polling = true;
    try {
      const result = await request("status", { refresh }); render(result.browsers);
      if (refresh) message("Verificação concluída. Veja o estado de cada navegador.");
      else if (nextRequest === 1) message("Escolha um navegador para instalar ou atualizar a extensão.");
    } catch (error) { message(error.message, true); }
    finally { polling = false; }
  }
  window.chrome.webview.addEventListener("message", ({ data }) => {
    if (data?.type !== "extensions") return;
    const call = pending.get(data.request); if (!call) return;
    clearTimeout(call.timeout); pending.delete(data.request);
    data.ok ? call.resolve(data) : call.reject(new Error(data.error || "Não foi possível concluir a operação."));
  });
  $("refresh").onclick = () => check(true);
  $("continue").onclick = async () => {
    if (!selected) return;
    let copied = false;
    try { await navigator.clipboard.writeText($("path").value); copied = true; } catch (_) {}
    try {
      await request("open_browser", { browser: selected.id });
      message(copied ? "Caminho copiado. Cole-o na seleção da pasta ou do arquivo no navegador." : "Navegador aberto. Copie manualmente o caminho indicado acima.");
    } catch (error) { message(error.message + " Você também pode copiar o caminho acima manualmente.", true); }
  };
  $("folder").onclick = () => selected && request("open_folder", { browser: selected.id }).catch((error) => message(error.message, true));
  check(); setInterval(() => check(), 3000);
})();
