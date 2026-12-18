(() => {
  const $ = (id) => document.getElementById(id);
  let saving = false;
  const show = (text, error = false) => { $("message").textContent = text; $("message").dataset.error = String(error); };
  window.chrome.webview.addEventListener("message", ({ data }) => {
    if (data?.type !== "suite_setup") return;
    $("save").disabled = false;
    if (!data.ok) { saving = false; show(data.error || "Não foi possível salvar o endereço.", true); return; }
    if (saving) {
      saving = false;
      if (data.restart) show("Endereço salvo. Para usar o novo servidor, clique com o botão direito no ícone do WebViewer na bandeja, escolha Sair e abra o aplicativo novamente.");
      else window.location.assign(data.next_url);
    } else {
      $("url").value = data.base_url || "";
      if (data.error) show(data.error, true);
    }
  });
  $("setup").addEventListener("submit", (event) => {
    event.preventDefault();
    if (saving) return;
    saving = true; $("save").disabled = true; show("Verificando a versão 3.0.x do SE Suite… Aguarde.");
    window.chrome.webview.postMessage({ type: "suite_setup", action: "save", url: $("url").value });
  });
  window.chrome.webview.postMessage({ type: "suite_setup", action: "status" });
})();
