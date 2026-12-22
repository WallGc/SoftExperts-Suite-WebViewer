(() => {
  const $ = (id) => document.getElementById(id);
  let nextRequest = 0;
  const pending = new Map();
  let updateState = { status: "idle", version: null, busy: false, progress: 0, message: "" };

  function request(type, action, extra = {}) {
    return new Promise((resolve, reject) => {
      const id = ++nextRequest;
      const timeout = setTimeout(() => { pending.delete(id); reject(new Error("O aplicativo não respondeu. Tente novamente.")); }, 300000);
      pending.set(id, { resolve, reject, timeout });
      window.chrome.webview.postMessage({ type, action, request: id, ...extra });
    });
  }
  const updateApi = (action, extra) => request("update", action, extra);

  window.chrome.webview.addEventListener("message", ({ data }) => {
    if (!["update"].includes(data?.type)) return;
    const call = pending.get(data.request); if (!call) return;
    clearTimeout(call.timeout); pending.delete(data.request);
    data.ok ? call.resolve(data) : call.reject(new Error(data.error || "Falha na operação."));
  });

  function setProgress(percent, label) {
    $("progress-fill").style.width = percent + "%";
    $("progress-percent").textContent = percent + "%";
    if (label) $("progress-label").textContent = label;
  }

  function setStatus(text, className) {
    $("status").textContent = text;
    $("status").className = "status " + (className || "");
  }

  function addDetail(line) {
    const el = $("details");
    el.hidden = false;
    el.textContent += (el.textContent ? "\n" : "") + line;
    el.scrollTop = el.scrollHeight;
  }

  function showButton(btnId, show) {
    $(btnId).hidden = !show;
  }

  async function startUpdate(install = false) {
    setProgress(0, "Iniciando…");
    setStatus(install ? "Preparando instalação…" : "Verificando atualizações…", "checking");
    showButton("btn-cancel", true);
    showButton("btn-close", false);
    showButton("btn-restart", false);

    try {
      // First check for updates
      const checkResult = await updateApi("check", {});
      updateState = checkResult.state || {};

      if (updateState.status === "current") {
        setProgress(100, "Atualizado");
        setStatus("Você já está na versão mais recente (" + (updateState.version || "desconhecida") + ").", "success");
        showButton("btn-cancel", false);
        showButton("btn-close", true);
        return;
      }

      if (updateState.status === "available" || install) {
        if (!install) {
          // Ask user to confirm install
          setStatus("Versão " + updateState.version + " disponível. Clique em Instalar para continuar.", "checking");
          showButton("btn-cancel", true);
          // Wait for user to click install - we'll handle this via a separate action
          return;
        }

        // Download phase
        setStatus("Baixando versão " + updateState.version + "…", "downloading");
        addDetail("Iniciando download do pacote de atualização…");
        
        const downloadResult = await updateApi("download", {});
        // The download will report progress via update_status messages
        
      } else if (updateState.status === "error") {
        setProgress(100, "Erro");
        setStatus("Erro ao verificar atualizações: " + (updateState.error || "Desconhecido"), "error");
        addDetail("Erro: " + (updateState.error || "Desconhecido"));
        showButton("btn-cancel", false);
        showButton("btn-close", true);
      }
    } catch (error) {
      setProgress(100, "Erro");
      setStatus("Falha: " + error.message, "error");
      addDetail("Exceção: " + error.message);
      showButton("btn-cancel", false);
      showButton("btn-close", true);
    }
  }

  // Handle progress updates from the app
  window.chrome.webview.addEventListener("message", ({ data }) => {
    if (data?.type === "update_progress") {
      const p = data.progress;
      if (p.status) updateState.status = p.status;
      if (p.version) updateState.version = p.version;
      if (typeof p.percent === "number") setProgress(p.percent, p.label || "");
      if (p.message) {
        setStatus(p.message, p.status === "error" ? "error" : p.status === "success" ? "success" : p.status);
        addDetail(p.message);
      }
      if (p.done) {
        showButton("btn-cancel", false);
        if (p.status === "success" || p.status === "ready") {
          showButton("btn-restart", true);
          setStatus(p.message || "Atualização concluída. Reinicie o aplicativo para usar a nova versão.", "success");
        } else {
          showButton("btn-close", true);
        }
      }
    }
  });

  $("btn-cancel").onclick = async () => {
    showButton("btn-cancel", false);
    showButton("btn-close", true);
    try { await updateApi("cancel", {}); } catch (_) {}
    setStatus("Cancelado pelo usuário.", "error");
  };

  $("btn-close").onclick = () => {
    window.chrome.webview.postMessage({ type: "update", action: "close", request: 0 });
  };

  $("btn-restart").onclick = async () => {
    showButton("btn-restart", false);
    setStatus("Reiniciando…", "success");
    try { await updateApi("install", {}); } catch (_) {}
  };

  // Initialize - check for updates on load
  startUpdate(false);

  // Also listen for update_status from the main app (broadcast)
  window.chrome.webview.addEventListener("message", ({ data }) => {
    if (data?.type === "update_status") {
      const u = data.update;
      if (u.version) $("version-badge").textContent = "v" + u.version;
    }
  });
})();