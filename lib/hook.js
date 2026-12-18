// Injetado via CDP (Page.addScriptToEvaluateOnNewDocument) em TODO documento:
// janela principal, iframes e popups. Não altera o comportamento da página —
// só observa e reporta via console.debug com o prefixo __HLOG__, que o logger
// Ruby captura (Runtime.consoleAPICalled) e transforma em eventos tipados.
(() => {
  if (window.__hlogInstalled) return;
  window.__hlogInstalled = true;

  const rawDebug = console.debug.bind(console); // guarda antes que a página sobrescreva console
  const CUSTOM_SCHEME = /^(urigeneric|seged|softexpert|sesuite-[\w-]+):/i;

  const send = (type, data) => {
    try { rawDebug("__HLOG__" + JSON.stringify(Object.assign({ type }, data))); } catch (_) {}
  };
  const clip = (s, n) => {
    if (s == null) return null;
    s = String(s).replace(/\s+/g, " ").trim();
    return s.length > n ? s.slice(0, n) + "…" : s;
  };
  const describe = (el) => {
    if (!el || !el.tagName) return null;
    return {
      tag: el.tagName.toLowerCase(),
      id: el.id || null,
      name: el.getAttribute("name"),
      cls: clip(el.className && el.className.baseVal !== undefined ? el.className.baseVal : el.className, 80),
      text: clip(el.innerText || el.value || el.title || el.alt, 100),
      href: el.getAttribute("href"),
      target: el.getAttribute("target"),
      onclick: clip(el.getAttribute("onclick"), 300),
    };
  };

  // window.open — registra argumentos e se o popup foi bloqueado (retorno null)
  const origOpen = window.open;
  window.open = function (url, name, features) {
    const w = origOpen.apply(this, arguments);
    send("window.open", {
      url: url == null ? "" : String(url),
      name: name || null,
      features: features || null,
      blocked: w == null,
    });
    return w;
  };

  // Cliques (fase de captura, antes da página tratar)
  document.addEventListener("click", (ev) => {
    const el = ev.target && ev.target.closest
      ? ev.target.closest("a,button,input,select,label,[onclick],[role=button],[role=menuitem],[role=tab],td,li") || ev.target
      : ev.target;
    const d = describe(el);
    if (!d) return;
    const href = d.href || "";
    const action = (d.text || "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
    if (["abrir dados", "abrir arquivo eletronico", "imprimir arquivo eletronico", "download de arquivo eletronico"].includes(action)) {
      try { window.top.chrome.webview.postMessage({ type: "suite_document_action", action }); } catch (_) {}
    }
    send(CUSTOM_SCHEME.test(href) ? "click.custom-scheme" : "click", { el: d, ctrl: ev.ctrlKey, shift: ev.shiftKey });
  }, true);

  document.addEventListener("dblclick", (ev) => send("dblclick", { el: describe(ev.target) }), true);

  // Envio de formulários
  document.addEventListener("submit", (ev) => {
    const f = ev.target;
    send("form.submit", {
      action: f.action || null,
      method: (f.method || "get").toUpperCase(),
      target: f.target || null,
      id: f.id || null,
      name: f.getAttribute("name"),
    });
  }, true);

  // form.submit() programático não dispara o evento "submit"
  const origSubmit = HTMLFormElement.prototype.submit;
  HTMLFormElement.prototype.submit = function () {
    send("form.submit()", {
      action: this.action || null,
      method: (this.method || "get").toUpperCase(),
      target: this.target || null,
      id: this.id || null,
      name: this.getAttribute("name"),
    });
    return origSubmit.apply(this, arguments);
  };

  // Fechamento de janela pelo script (comum em popups do SoftExpert)
  const origClose = window.close;
  window.close = function () {
    send("window.close", {});
    return origClose.apply(this, arguments);
  };

  window.addEventListener("beforeunload", () => send("beforeunload", {}), true);
})();
