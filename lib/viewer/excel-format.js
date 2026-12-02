// Formatos Excel via SheetJS SSF; separadores numéricos seguem o leitor em pt-BR.
(function (root) {
  const ssf = typeof module === "object" && module.exports ? require("./ssf.js") : root.SSF;
  const builtins = ssf.get_table();

  function codeFor(id, custom = {}) {
    // O formato 14 é localizado pelo próprio Excel.
    return custom[id] ?? (id === 14 ? "dd/mm/yyyy" : builtins[id]) ?? "General";
  }

  function format(raw, code = "General", options = {}) {
    const value = Number(raw);
    if (!Number.isFinite(value)) return String(raw);
    try {
      if (ssf.is_date(code)) return ssf.format(code, value, options);
      // Protege pontuação literal ("R$", "kg", máscaras com \\.) antes de
      // localizar apenas os separadores produzidos pelo formatador numérico.
      const literals = [];
      const protect = (literal) => {
        const token = String.fromCharCode(0xE000 + literals.length);
        literals.push(literal);
        return '"' + token + '"';
      };
      const protectedCode = code.replace(/"([^\"]*)"|\\(.)|\[\$([^\]]*)\]/g, (all, quoted, escaped, currency) => {
        if (quoted !== undefined) return protect(quoted);
        if (escaped !== undefined) return protect(escaped);
        const symbol = currency.replace(/-[0-9a-f]+$/i, "");
        return symbol ? protect(symbol) : all;
      });
      return ssf.format(protectedCode, value, options)
        .replace(/[.,]/g, (separator) => separator === "." ? "," : ".")
        .replace(/[\uE000-\uF8FF]/g, (token) => literals[token.charCodeAt(0) - 0xE000] ?? token);
    } catch (_) {
      // Formato não suportado: mantém o valor sem inventar agrupamento ou arredondar.
      return String(raw).replace(".", ",");
    }
  }

  const api = { codeFor, format };
  if (typeof module === "object" && module.exports) module.exports = api;
  else root.ExcelFormat = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
