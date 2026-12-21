const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");

class Element {
  constructor(id = "") { this.id = id; this.value = ""; this.children = []; this.hidden = false; this.textContent = ""; }
  append(...items) { this.children.push(...items); }
  replaceChildren(...items) { this.children = items; }
  querySelectorAll() { return []; }
}

(async () => {
  const html = fs.readFileSync(require.resolve("../lib/viewer/settings.html"), "utf8");
  const elements = Object.fromEntries([...html.matchAll(/\bid="([^"]+)"/g)].map((m) => [m[1], new Element(m[1])]));
  elements["ai-source"].value = "documentos";
  const calls = [], responses = [];
  const context = vm.createContext({
    document: { getElementById(id) { assert(elements[id], `Missing control: ${id}`); return elements[id]; }, createElement: () => new Element() },
    Option: function (text, value) { const element = new Element(); element.textContent = text; element.value = String(value); return element; },
    ai: async (action, extra) => {
      calls.push({ action, ...JSON.parse(JSON.stringify(extra || {})) });
      const result = responses.shift() || { ok: true, data: { documentos: [], workflows: [], proximo_offset: null, metadados_complementares: true } };
      return await result;
    },
    $: (id) => { assert(elements[id], `Missing control: ${id}`); return elements[id]; },
    say: (el, text) => { el.textContent = text; },
    setInterval() {}, navigator: {}
  });
  const source = fs.readFileSync(require.resolve("../lib/viewer/settings.js"), "utf8");
  vm.runInContext(source.slice(source.indexOf("  // Local connection status only."), source.indexOf("  // ------------------------------------------------------------ início")), context);
  const settle = () => new Promise((resolve) => setImmediate(resolve));
  const submit = async () => { elements["ai-search-form"].onsubmit({ preventDefault() {} }); await settle(); };

  elements["ai-owner"].value = "Maria";
  elements["ai-status"].value = "1,2,3,6";
  elements["ai-created-from"].value = "2026-12-06";
  elements["ai-created-to"].value = "2026-12-21";
  await submit();
  assert.equal(calls.at(-1).tool, "pesquisar_documentos");
  assert.deepEqual(calls.at(-1).arguments.criacao, { inicio: "2026-12-06", fim: "2026-12-21" });
  assert.deepEqual(calls.at(-1).arguments.situacoes, [1, 2, 3, 6]);
  assert.equal(calls.at(-1).arguments.responsavel, "Maria");
  elements["ai-created-to"].value = "";
  const count = calls.length;
  await submit();
  assert.equal(calls.length, count, "Incomplete period should be explained before querying");
  assert.match(elements["ai-search-msg"].textContent, /início e o fim/);

  elements["ai-source"].value = "workflows";
  elements["ai-source"].onchange();
  assert.equal(elements["ai-document-filters"].hidden, true);
  assert.equal(elements["ai-workflow-filters"].hidden, false);
  elements["ai-starter"].value = "usuario_atual";
  elements["ai-start-op"].value = "inicio_semana";
  elements["ai-start-op"].onchange();
  assert.equal(elements["ai-start-date-label"].hidden, true);
  elements["ai-finish-op"].value = "gt";
  elements["ai-finish-op"].onchange();
  assert.equal(elements["ai-finish-date-label"].hidden, false);
  elements["ai-finish-date"].value = "2026-12-01";
  elements["ai-model"].value = JSON.stringify({ codigo: 11, tipo: "activity" });
  responses.push({ ok: true, data: { workflows: [{ identificador: "CM 001", titulo: "Teste", iniciador: { nome: "Iniciadora" },
    modelo: { nome: "Mudanças" }, situacao_revisao: { nome: "Avaliação" }, atividades: [{ nome: "Avaliar", responsavel: "Executora" }] }], proximo_offset: 25, metadados_complementares: true } });
  await submit();
  assert.equal(calls.at(-1).tool, "pesquisar_workflows");
  assert.equal(calls.at(-1).arguments.iniciadores, "usuario_atual");
  assert.deepEqual(calls.at(-1).arguments.inicio, { operador: "gte", periodo: "inicio_semana" });
  assert.deepEqual(calls.at(-1).arguments.termino, { operador: "gt", data: "2026-12-01" });
  assert.deepEqual(calls.at(-1).arguments.modelo, { codigo: 11, tipo: "activity" });
  assert.equal(calls.at(-1).arguments.responsavel, undefined, "Document filters must not leak to WF022");
  assert(elements["ai-results"].children[0], elements["ai-search-msg"].textContent);
  const text = elements["ai-results"].children[0].children.map((e) => e.textContent).join(" ");
  assert.match(text, /Iniciadora/); assert.match(text, /Executora/); assert.match(text, /Avaliação/);
  elements["ai-next"].onclick(); await settle();
  assert.equal(calls.at(-1).arguments.offset, 25);
  assert.equal(calls.at(-1).tool, "pesquisar_workflows");

  responses.push({ ok: true, data: { usuarios: [{ codigo: 5, nome: "Ana", identificador: "ana" }], proximo_offset: null } });
  await elements["ai-find-users"].onclick();
  assert.equal(calls.at(-1).tool, "pesquisar_usuarios");
  assert.equal(elements["ai-starter"].children[2].value, "5");
  responses.push({ ok: true, data: { modelos: [{ codigo: 11, tipo: "activity", nome: "Mudanças", identificador: "CM" }] } });
  await elements["ai-load-models"].onclick();
  assert.equal(calls.at(-1).tool, "listar_modelos_workflow");
  assert.deepEqual(JSON.parse(elements["ai-model"].children[1].value), { codigo: 11, tipo: "activity" });

  let finish;
  responses.push(new Promise((resolve) => { finish = resolve; }));
  elements["ai-search-form"].onsubmit({ preventDefault() {} });
  elements["ai-source"].value = "documentos"; elements["ai-source"].onchange();
  finish({ ok: true, data: { workflows: [{ identificador: "old result" }], proximo_offset: 25 } });
  await settle();
  assert.equal(elements["ai-results"].children.length, 0, "A late workflow response must not repopulate the document view");
  assert.equal(elements["ai-next"].hidden, true);
  console.log("Settings queries: document/workflow filters, lookups, result roles, pagination and stale responses passed.");
})().catch((error) => { console.error(error); process.exitCode = 1; });
