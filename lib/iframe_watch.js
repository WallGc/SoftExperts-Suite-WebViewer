// Injetado pelo app (ExecuteScript) no documento principal de cada aba ao concluir a
// navegação. Detecta o iframe de conteúdo da página e:
//   - informa o app ({type: "sesuite_iframe", src}) para habilitar "Iframe no Navegador";
//   - mostra um botão fixo no canto inferior direito para abrir o iframe no navegador.
// O botão fica num shadow DOM fechado: o CSS da página não o altera e vice-versa.
(() => {
  if (window.__sesuiteIframeWatch) { window.__sesuiteIframeWatch.scan(); return; }
  const post = (msg) => { try { window.chrome.webview.postMessage(msg); } catch (_) {} };

  // Endereço atual do iframe: o real (mesma origem) ou o atributo src.
  const frameUrl = (frame) => {
    try {
      const href = frame.contentWindow && frame.contentWindow.location.href;
      if (href && /^https?:/i.test(href)) return href;
    } catch (_) { /* outra origem: usa o src */ }
    return frame.src || "";
  };

  // Escolhe o maior iframe visível; ignora iframes ocultos ou pequenos (keep-alive, rastreio).
  const pick = () => {
    let best = null, bestArea = 0;
    for (const frame of document.querySelectorAll("iframe, frame")) {
      const url = frameUrl(frame);
      if (!/^https?:/i.test(url)) continue;
      const rect = frame.getBoundingClientRect();
      if (rect.width < 200 || rect.height < 120) continue;
      const style = getComputedStyle(frame);
      if (style.display === "none" || style.visibility === "hidden" || Number(style.opacity) === 0) continue;
      const area = rect.width * rect.height;
      if (area > bestArea) { best = url; bestArea = area; }
    }
    return best;
  };

  const host = document.createElement("sesuite-iframe-action");
  host.style.cssText = "all: initial; position: fixed; right: 18px; bottom: 18px; z-index: 2147483647; display: none;";
  const root = host.attachShadow({ mode: "closed" });
  root.innerHTML = `
    <style>
      :host { all: initial; }
      button {
        display: flex; align-items: center; gap: 0; height: 40px; min-width: 40px; padding: 0 11px;
        border: 1px solid rgba(255,255,255,.18); border-radius: 20px; cursor: pointer;
        background: #0f6cbd; color: #fff; font: 600 13px "Segoe UI", system-ui, sans-serif;
        box-shadow: 0 6px 18px rgba(0,0,0,.28), 0 1px 3px rgba(0,0,0,.2);
        opacity: .9; transition: opacity .15s, background .15s, gap .18s, padding .18s, transform .15s;
      }
      button:hover, button:focus-visible { opacity: 1; background: #115ea3; gap: 8px; padding: 0 16px 0 12px; }
      button:active { transform: scale(.97); }
      button:focus-visible { outline: 2px solid #fff; outline-offset: 2px; }
      svg { flex-shrink: 0; }
      span { max-width: 0; overflow: hidden; white-space: nowrap; transition: max-width .2s ease; }
      button:hover span, button:focus-visible span { max-width: 240px; }
    </style>
    <button type="button" aria-label="Abrir iframe em nova guia do navegador" title="Abrir o conteúdo desta página (iframe) em uma nova guia do navegador padrão — Ctrl+P">
      <svg width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6"
        stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
        <path d="M9.5 2.5h4v4"/><path d="M13.5 2.5 7.5 8.5"/>
        <path d="M12 9.5v3a1 1 0 0 1-1 1H3.5a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1h3"/>
      </svg>
      <span>Abrir iframe em nova guia</span>
    </button>`;
  root.querySelector("button").addEventListener("click", (event) => {
    event.preventDefault();
    event.stopPropagation();
    post({ type: "sesuite_iframe_open" });
  });

  let current;
  const scan = () => {
    const src = pick();
    if (!host.isConnected && document.documentElement) document.documentElement.appendChild(host);
    const display = src ? "block" : "none";
    if (host.style.display !== display) host.style.display = display; // evita laço com o observer
    if (src !== current) {
      current = src;
      post({ type: "sesuite_iframe", src: src || null });
    }
  };
  let timer = null;
  const schedule = () => { if (!timer) timer = setTimeout(() => { timer = null; scan(); }, 300); };
  new MutationObserver(schedule).observe(document.documentElement,
    { childList: true, subtree: true, attributes: true, attributeFilter: ["src", "style", "class", "hidden"] });
  window.addEventListener("resize", schedule);
  setInterval(scan, 2000); // navegação dentro do iframe não gera mutação no documento principal
  window.__sesuiteIframeWatch = { scan };
  scan();
})();
