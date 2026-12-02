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
      if (data.restart) show("Endereço salvo. Feche todas as janelas do aplicativo e abra novamente para usar o novo servidor.");
      else window.location.assign(data.next_url);
    } else {
      $("url").value = data.base_url || "";
      if (data.error) show(data.error, true);
    }
  });
  $("setup").addEventListener("submit", (event) => {
    event.preventDefault();
    if (saving) return;
    saving = true; $("save").disabled = true; show("Salvando endereço...");
    window.chrome.webview.postMessage({ type: "suite_setup", action: "save", url: $("url").value });
  });
  window.chrome.webview.postMessage({ type: "suite_setup", action: "status" });
})();
