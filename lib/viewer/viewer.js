// Leitor de documentos do app (modo leitura). Lê info.json + o arquivo preparado pelo
// lib/doc_reader.rb e exibe: Word (.docx, via docx-preview), Excel (.xlsx, leitor próprio),
// PDF (visualizador do WebView2), CSV/texto, imagens e .zip. Outros formatos: botão para
// abrir no aplicativo original do SoftExpert.
(() => {
  const $ = (id) => document.getElementById(id);
  const docId = new URLSearchParams(location.search).get("doc") || "";
  const main = $("main");
  const send = (action, extra = {}) => {
    try { window.chrome.webview.postMessage(Object.assign({ type: "leitor", action, doc: docId }, extra)); } catch (_) {}
  };
  const esc = (s) => String(s ?? "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

  // ------------------------------------------------------------------ zoom
  let zoom = 1, zoomTarget = null, wordWidth = 0, fitWidth = false, manualZoom = false;
  const applyZoom = () => {
    if (fitWidth && wordWidth && zoomTarget?.isConnected) {
      zoom = Math.min(1, Math.max(0.05, (main.clientWidth - 32) / wordWidth));
    }
    $("zoom-val").textContent = Math.round(zoom * 100) + "%";
    $("fit-width").setAttribute("aria-pressed", String(fitWidth));
    if (zoomTarget) zoomTarget.style.zoom = zoom;
  };
  const setZoom = (z) => {
    fitWidth = false; manualZoom = true;
    zoom = Math.min(4, Math.max(0.1, Math.round(z * 100) / 100)); applyZoom();
  };
  $("fit-width").onclick = () => { fitWidth = true; manualZoom = false; applyZoom(); };
  new ResizeObserver(() => { if (fitWidth) applyZoom(); }).observe(main);
  $("zoom-in").onclick = () => setZoom(zoom + 0.1);
  $("zoom-out").onclick = () => setZoom(zoom - 0.1);
  main.addEventListener("wheel", (e) => { if (e.ctrlKey) { e.preventDefault(); setZoom(zoom + (e.deltaY < 0 ? 0.1 : -0.1)); } }, { passive: false });
  document.addEventListener("keydown", (e) => {
    if (!e.ctrlKey) return;
    if (e.key === "+" || e.key === "=") { e.preventDefault(); setZoom(zoom + 0.1); }
    else if (e.key === "-") { e.preventDefault(); setZoom(zoom - 0.1); }
    else if (e.key === "0") { e.preventDefault(); setZoom(1); }
    else if ((e.key === "p" || e.key === "s") && document.body.classList.contains("noprint")) e.preventDefault();
  });
  $("open-original").onclick = () => {
    const rect = $("open-original").getBoundingClientRect();
    send("abrir_menu", { x: rect.left, y: rect.bottom });
  };
  $("download").onclick = () => { $("download").disabled = true; send("download"); };
  let downloadTimer = null;
  window.chrome?.webview?.addEventListener("message", (e) => {
    const context = e.data;
    if (context?.type === "download_result") {
      clearTimeout(downloadTimer);
      $("download-status").textContent = context.message || "";
      $("download-status").hidden = !context.message;
      if (context.message) downloadTimer = setTimeout(() => { $("download-status").hidden = true; }, 8000);
      return;
    }
    if (context?.type !== "reader_context") return;
    $("reader-actions").hidden = context.embedded;
    $("download").disabled = !context.download;
    $("download").title = context.downloadReason || "Baixar arquivo original";
  });
  send("contexto");

  const status = (html, spinner = false) => {
    zoomTarget = null;
    wordWidth = 0; fitWidth = false;
    $("fit-width").hidden = true;
    main.innerHTML = `<div id="status">${spinner ? '<div class="spinner"></div>' : ""}${html}</div>`;
  };
  const unsupported = (why, note) => {
    status(`<div class="big">${esc(why)}</div>
      <div>${note ? "Não foi possível converter: " + esc(note) : "Este formato ainda não tem leitura dentro do app."}</div>
      <button class="primary" id="btn-orig">Abrir no aplicativo original</button>`);
    $("btn-orig").onclick = () => send("abrir_original");
  };

  // ------------------------------------------------------------------ Word (.docx)
  const xmlEsc = (s) => String(s ?? "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;").replace(/'/g, "&apos;");

  // Preenche os campos DOCVARIABLE com as variáveis do SoftExpert (.exp), como o visualizador oficial
  async function applyDocVariables(buf, vars) {
    if (!vars || !Object.keys(vars).length) return buf;
    try {
      const zip = await JSZip.loadAsync(buf);
      const find = (raw) => {
        const k = String(raw || "").replace(/&quot;/gi, "").replace(/["']/g, "").trim();
        return vars[k] ?? vars[k.toUpperCase()];
      };
      const fill = (part, val) => {
        let first = true;
        return part.replace(/<w:t(?:\s+[^>]*)?>[\s\S]*?<\/w:t>/gi, () => {
          if (!first) return "<w:t></w:t>";
          first = false;
          return `<w:t xml:space="preserve">${xmlEsc(val).replace(/\n/g, "</w:t><w:br/><w:t>")}</w:t>`;
        });
      };
      const varRe = /DOCVARIABLE\s+(?:&quot;|"|')?([^"'\s\\&]+)/i;
      const names = Object.keys(zip.files).filter((n) => /^word\/(document|header\d*|footer\d*|footnotes|endnotes)\.xml$/i.test(n));
      for (const name of names) {
        let xml = await zip.file(name).async("string"), changed = false;
        xml = xml.replace(/(<w:fldSimple\b[^>]*w:instr="([^"]*)"[^>]*>)([\s\S]*?)(<\/w:fldSimple>)/gi, (full, open, instr, inner, close) => {
          const m = instr.match(varRe); const val = m && find(m[1]);
          if (val === undefined || val === null) return full;
          changed = true; return open + fill(inner, val) + close;
        });
        xml = xml.replace(/(<w:fldChar\b[^>]*w:fldCharType="begin"[^>]*\/>[\s\S]*?<w:fldChar\b[^>]*w:fldCharType="separate"[^>]*\/>)([\s\S]*?)(<w:fldChar\b[^>]*w:fldCharType="end"[^>]*\/>)/gi,
          (full, before, value, end) => {
            if (!/DOCVARIABLE/i.test(before)) return full;
            const instr = [...before.matchAll(/<w:instrText(?:\s+[^>]*)?>([\s\S]*?)<\/w:instrText>/gi)].map((x) => x[1]).join("");
            const m = instr.match(varRe); const val = m && find(m[1]);
            if (val === undefined || val === null) return full;
            changed = true; return before + fill(value, val) + end;
          });
        if (changed) zip.file(name, xml);
      }
      return await zip.generateAsync({ type: "arraybuffer" });
    } catch (_) { return buf; }
  }

  async function renderDocx(buf, info) {
    const data = await applyDocVariables(buf, info.vars);
    const wrap = document.createElement("div");
    wrap.id = "doc-wrap";
    main.innerHTML = ""; main.appendChild(wrap);
    await docx.renderAsync(data, wrap, null, {
      className: "docx", inWrapper: true, breakPages: true, ignoreLastRenderedPageBreak: true,
      renderHeaders: true, renderFooters: true, renderFootnotes: true, renderEndnotes: true, experimental: true
    });
    await Promise.allSettled([...wrap.querySelectorAll("img")].map((img) => img.decode()));
    await document.fonts.ready;
    // Mede também tabelas, desenhos e recuos que ultrapassam a página nominal.
    // O espaço extra fica no leitor, sem alterar as margens definidas no Word.
    const wrapper = wrap.querySelector(".docx-wrapper");
    const origin = wrapper.getBoundingClientRect();
    let left = 0, top = 0, right = wrapper.scrollWidth, bottom = wrapper.scrollHeight;
    for (const element of wrapper.querySelectorAll("*")) {
      const rect = element.getBoundingClientRect();
      if (!rect.width && !rect.height) continue;
      left = Math.min(left, rect.left - origin.left);
      top = Math.min(top, rect.top - origin.top);
      right = Math.max(right, rect.right - origin.left);
      bottom = Math.max(bottom, rect.bottom - origin.top);
    }
    wrap.style.width = wrapper.style.width = Math.ceil(right) + "px";
    wrap.style.paddingLeft = (16 + Math.ceil(-left)) + "px";
    wrap.style.paddingTop = (16 + Math.ceil(-top)) + "px";
    wrapper.style.minHeight = Math.ceil(bottom) + "px";
    wordWidth = wrap.offsetWidth;
    fitWidth = !manualZoom;
    $("fit-width").hidden = false;
    zoomTarget = wrap; applyZoom();
    wrap.dataset.layoutReady = "true";
  }

  // ------------------------------------------------------------------ Excel (.xlsx)
  const colName = (n) => { let s = ""; for (n++; n > 0; n = Math.floor((n - 1) / 26)) s = String.fromCharCode(65 + (n - 1) % 26) + s; return s; };
  const colIndex = (letters) => [...letters].reduce((a, c) => a * 26 + c.charCodeAt(0) - 64, 0) - 1;
  const parseRef = (ref) => { const m = /^([A-Z]+)(\d+)$/.exec(ref || ""); return m ? { c: colIndex(m[1]), r: +m[2] - 1 } : null; };
  const parseXml = (s) => new DOMParser().parseFromString(s, "application/xml");
  const kids = (el, tag) => el ? [...el.getElementsByTagName(tag)] : [];

  async function renderXlsx(buf) {
    const zip = await JSZip.loadAsync(buf);
    const read = async (p) => { const f = zip.file(p); return f ? f.async("string") : null; };
    const wb = parseXml(await read("xl/workbook.xml"));
    const rels = parseXml(await read("xl/_rels/workbook.xml.rels") || "<r/>");
    const relMap = {};
    kids(rels, "Relationship").forEach((r) => {
      const t = r.getAttribute("Target");
      relMap[r.getAttribute("Id")] = t.startsWith("/") ? t.slice(1) : "xl/" + t.replace(/^\.\//, "");
    });
    const shared = [];
    const ss = await read("xl/sharedStrings.xml");
    if (ss) kids(parseXml(ss), "si").forEach((si) => shared.push(kids(si, "t").filter((t) => t.parentNode.nodeName !== "rPh").map((t) => t.textContent).join("")));

    // Cada estilo referencia um formato numérico; Geral não acrescenta milhares.
    const formats = [];
    const date1904 = ["1", "true"].includes(wb.getElementsByTagName("workbookPr")[0]?.getAttribute("date1904"));
    const st = await read("xl/styles.xml");
    if (st) {
      const sx = parseXml(st), custom = {};
      kids(sx, "numFmt").forEach((f) => custom[f.getAttribute("numFmtId")] = f.getAttribute("formatCode") || "");
      const xfs = sx.getElementsByTagName("cellXfs")[0];
      kids(xfs, "xf").forEach((xf) => {
        formats.push(ExcelFormat.codeFor(+xf.getAttribute("numFmtId"), custom));
      });
    }

    const sheets = kids(wb, "sheet").filter((s) => s.getAttribute("state") !== "hidden" && s.getAttribute("state") !== "veryHidden")
      .map((s) => ({ name: s.getAttribute("name"), path: relMap[s.getAttribute("r:id")] }));
    const bar = $("sheets");
    bar.innerHTML = "";
    bar.hidden = false; main.classList.add("has-tabs"); // abas das planilhas (como no Excel)
    const cache = {};

    async function show(i) {
      [...bar.children].forEach((b, j) => b.classList.toggle("active", i === j));
      if (!cache[i]) cache[i] = await buildSheet(await read(sheets[i].path));
      main.innerHTML = ""; main.appendChild(cache[i]); zoomTarget = cache[i]; applyZoom();
      main.scrollTo(0, 0);
    }

    async function buildSheet(xmlText) {
      const holder = document.createElement("div");
      if (!xmlText) { holder.innerHTML = '<div class="note">Planilha vazia.</div>'; return holder; }
      const x = parseXml(xmlText), cells = new Map();
      let maxR = 0, maxC = 0;
      const MAX_ROWS = 5000;
      for (const row of kids(x, "row")) {
        const r = +row.getAttribute("r") - 1;
        if (r >= MAX_ROWS) break;
        for (const c of kids(row, "c")) {
          const ref = parseRef(c.getAttribute("r")); if (!ref) continue;
          const t = c.getAttribute("t"), s = +(c.getAttribute("s") || 0);
          const v = c.getElementsByTagName("v")[0]?.textContent;
          let text = "", num = false;
          if (t === "s") text = shared[+v] ?? "";
          else if (t === "inlineStr") text = kids(c, "t").map((n) => n.textContent).join("");
          else if (t === "b") text = v === "1" ? "VERDADEIRO" : "FALSO";
          else if (t === "str" || t === "e") text = v ?? "";
          else if (v !== undefined && v !== "") {
            num = true;
            text = ExcelFormat.format(v, formats[s] ?? "General", { date1904 });
          }
          if (text === "") continue;
          cells.set(ref.r + ":" + ref.c, { text, num });
          maxR = Math.max(maxR, ref.r); maxC = Math.max(maxC, ref.c);
        }
      }
      // células mescladas
      const merged = new Map(), covered = new Set();
      kids(x, "mergeCell").forEach((m) => {
        const [a, b] = (m.getAttribute("ref") || "").split(":").map(parseRef);
        if (!a || !b) return;
        merged.set(a.r + ":" + a.c, { rs: b.r - a.r + 1, cs: b.c - a.c + 1 });
        for (let r = a.r; r <= b.r; r++) for (let c = a.c; c <= b.c; c++) if (r !== a.r || c !== a.c) covered.add(r + ":" + c);
      });
      // larguras das colunas
      const widths = [];
      kids(x, "col").forEach((col) => {
        const w = parseFloat(col.getAttribute("width") || "0");
        for (let i = +col.getAttribute("min") - 1; i < +col.getAttribute("max") && i < 400; i++) widths[i] = col.getAttribute("hidden") === "1" ? 0 : w;
      });

      maxC = Math.min(maxC, 200);
      let html = '<table class="grid"><colgroup><col style="width:44px">';
      for (let c = 0; c <= maxC; c++) html += `<col style="width:${Math.max(24, Math.round((widths[c] ?? 9) * 7.5))}px">`;
      html += '</colgroup><thead><tr><th class="rowh corner"></th>';
      for (let c = 0; c <= maxC; c++) html += `<th>${colName(c)}</th>`;
      html += "</tr></thead><tbody>";
      for (let r = 0; r <= maxR; r++) {
        html += `<tr><td class="rowh">${r + 1}</td>`;
        for (let c = 0; c <= maxC; c++) {
          const key = r + ":" + c;
          if (covered.has(key)) continue;
          const cell = cells.get(key), m = merged.get(key);
          const span = m ? ` rowspan="${m.rs}" colspan="${m.cs}"` : "";
          html += cell ? `<td${span}${cell.num ? ' class="num"' : ""} title="${esc(cell.text)}">${esc(cell.text)}</td>` : `<td${span}></td>`;
        }
        html += "</tr>";
      }
      html += "</tbody></table>";
      if (kids(x, "row").length > MAX_ROWS) html += `<div class="note">Mostrando as primeiras ${MAX_ROWS} linhas.</div>`;
      holder.innerHTML = html;
      return holder;
    }

    sheets.forEach((s, i) => {
      const b = document.createElement("button");
      b.textContent = s.name; b.onclick = () => show(i);
      bar.appendChild(b);
    });
    if (!sheets.length) return unsupported("Pasta de trabalho sem planilhas visíveis.");
    await show(0);
  }

  // ------------------------------------------------------------------ CSV / texto / imagem / PDF
  function renderCsv(text) {
    const first = text.split(/\r?\n/, 1)[0] || "";
    const sep = (first.match(/;/g) || []).length >= (first.match(/,/g) || []).length ? ";" : ",";
    const rows = [];
    let row = [], cur = "", q = false;
    for (let i = 0; i < text.length; i++) {
      const ch = text[i];
      if (q) { if (ch === '"') { if (text[i + 1] === '"') { cur += '"'; i++; } else q = false; } else cur += ch; }
      else if (ch === '"') q = true;
      else if (ch === sep) { row.push(cur); cur = ""; }
      else if (ch === "\n" || ch === "\r") { if (ch === "\r" && text[i + 1] === "\n") i++; row.push(cur); rows.push(row); row = []; cur = ""; }
      else cur += ch;
    }
    if (cur || row.length) { row.push(cur); rows.push(row); }
    const cols = Math.max(0, ...rows.map((r) => r.length));
    let html = '<table class="grid"><thead><tr><th class="rowh corner"></th>';
    for (let c = 0; c < cols; c++) html += `<th>${colName(c)}</th>`;
    html += "</tr></thead><tbody>";
    rows.slice(0, 20000).forEach((r, i) => {
      html += `<tr><td class="rowh">${i + 1}</td>` + r.map((v) => `<td title="${esc(v)}">${esc(v)}</td>`).join("") + "</tr>";
    });
    const holder = document.createElement("div");
    holder.innerHTML = html + "</tbody></table>";
    main.innerHTML = ""; main.appendChild(holder); zoomTarget = holder; applyZoom();
  }

  const decodeText = (buf) => {
    try { return new TextDecoder("utf-8", { fatal: true }).decode(buf); } catch (_) { return new TextDecoder("windows-1252").decode(buf); }
  };

  function renderPdf(url, info) {
    const noTools = info.flags && (info.flags.disablesave === "1" || (info.flags.disableprint && info.flags.disableprint !== "0"));
    main.innerHTML = `<iframe class="pdf" src="${url}${noTools ? "#toolbar=0" : ""}"></iframe>`;
    zoomTarget = null;
    ["zoom-in", "zoom-out", "zoom-val"].forEach((id) => $(id).hidden = true);
  }

  function renderImage(url) {
    main.innerHTML = `<div class="img-wrap"><img src="${url}" alt=""></div>`;
    zoomTarget = main.firstChild; applyZoom();
  }

  // ------------------------------------------------------------------ início
  async function renderBuffer(buf, ext, info, url) {
    $("kind").hidden = false;
    $("kind").textContent = info.label || ext.replace(".", "").toUpperCase();
    if (ext === ".docx" || ext === ".docm" || ext === ".dotx") return renderDocx(buf, info);
    if (ext === ".xlsx" || ext === ".xlsm" || ext === ".xltx") return renderXlsx(buf);
    if (ext === ".csv") return renderCsv(decodeText(buf));
    if ([".txt", ".log", ".xml", ".json", ".ini", ".exp"].includes(ext)) {
      main.innerHTML = `<pre class="txt">${esc(decodeText(buf))}</pre>`; zoomTarget = main.firstChild; return applyZoom();
    }
    if (ext === ".pdf") return renderPdf(url, info);
    if ([".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".svg"].includes(ext)) return renderImage(url);
    if (ext === ".zip") return renderZip(buf, info);
    return unsupported(`Arquivo ${ext ? ext.toUpperCase().slice(1) : "sem extensão"}`, info.note);
  }

  async function renderZip(buf, info) {
    const zip = await JSZip.loadAsync(buf);
    const names = Object.keys(zip.files).filter((n) => !zip.files[n].dir);
    const pick = names.find((n) => /\.(docx|xlsx|xlsm|pdf|csv)$/i.test(n));
    if (!pick) return unsupported("Pacote .zip sem documento suportado");
    const inner = await zip.file(pick).async("arraybuffer");
    const ext = (pick.match(/\.[^.]+$/) || [""])[0].toLowerCase();
    const blobUrl = URL.createObjectURL(new Blob([inner], { type: ext === ".pdf" ? "application/pdf" : "application/octet-stream" }));
    return renderBuffer(inner, ext, info, blobUrl);
  }

  async function start() {
    if (!/^[0-9a-f]+$/.test(docId)) return status('<div class="big">Documento inválido.</div>');
    try {
      const getInfo = async () => (await fetch(`${docId}/info.json`, { cache: "no-store" })).json();
      let info = await getInfo();
      // formato antigo sendo convertido pelo Word/Excel da máquina: espera terminar
      while (info.pending) {
        $("title").textContent = info.title || info.name;
        status(`<div class="big">${esc(info.pending)}</div><div>Leva alguns segundos na primeira vez.</div>`, true);
        await new Promise((r) => setTimeout(r, 600));
        info = await getInfo();
      }
      if (info.note) console.warn("conversão:", info.note);
      document.title = info.title || "Documento";
      $("title").textContent = info.title || info.name;
      $("title").title = `${info.title || ""}\n${info.name || ""}`;
      const f = info.flags || {};
      if (f.disableprint && f.disableprint !== "0") document.body.classList.add("noprint");
      const url = `${docId}/${info.file}`;
      const buf = await (await fetch(url, { cache: "no-store" })).arrayBuffer();
      await renderBuffer(buf, info.ext || "", info, url);
      send("aberto", { ext: info.ext });
    } catch (e) {
      status(`<div class="big">Não foi possível exibir o documento.</div><div>${esc(e.message || e)}</div>
        <button class="primary" id="btn-orig">Abrir no aplicativo original</button>`);
      const b = $("btn-orig"); if (b) b.onclick = () => send("abrir_original");
      send("erro", { erro: String(e.message || e) });
    }
  }
  start();
})();
