const $ = (id) => document.getElementById(id);
const api = globalThis.browser || globalThis.chrome;
let permissionOrigin = null;
function render(status) {
  $("status").textContent = status.message || "Aguardando aplicativo...";
  $("status").dataset.ok = String(!!status.ok);
  $("enabled").checked = status.enabled !== false;
  permissionOrigin = status.permissionOrigin || null;
  $("authorize").hidden = !status.permissionRequired;
  $("scope").textContent = status.host ? `Somente ${status.host}. Nenhum outro servidor é sincronizado.` : "Configure o endereço do SE Suite no aplicativo.";
  document.querySelectorAll("button").forEach((button) => { button.disabled = button.id !== "authorize" && (status.enabled === false || !!status.permissionRequired); });
}
async function send(message) {
  document.querySelectorAll("button").forEach((button) => { button.disabled = true; });
  try { render(await api.runtime.sendMessage(message)); }
  catch (_) { render({ ok: false, message: "Reabra a extensão e tente novamente." }); }
}
$("enabled").onchange = () => send({ type: "enabled", enabled: $("enabled").checked });
$("sync").onclick = () => send({ type: "sync" });
$("edge").onclick = () => send({ type: "sync", mode: "edge" });
$("app").onclick = () => send({ type: "sync", mode: "app" });
$("authorize").onclick = () => {
  if (!permissionOrigin) return;
  // A solicitacao precisa partir diretamente do clique do usuario.
  api.permissions.request({ origins: [permissionOrigin] }).then((granted) => {
    if (granted) send({ type: "sync" });
    else $("status").textContent = "Acesso não autorizado. Clique novamente quando quiser permitir a sincronização.";
  }).catch(() => { $("status").textContent = "Não foi possível solicitar acesso. Reabra a extensão."; });
};
send({ type: "status" });
