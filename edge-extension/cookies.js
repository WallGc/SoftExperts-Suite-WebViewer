/* Cookies do SoftExpert: conversão e aplicação sem alterar outros sites. */
(function (root) {
  function createScope(baseUrl) {
  const site = new URL(baseUrl);
  if (!["http:", "https:"].includes(site.protocol) || site.username || site.password ||
      !/^[a-z0-9_.-]+$/i.test(site.hostname)) throw new Error("Endereço do SE Suite inválido.");
  const HOST = site.hostname.toLowerCase();
  const ORIGIN = site.origin;
  const MATCH_PATTERN = `${site.protocol}//${HOST}/*`;
  const key = (cookie) => JSON.stringify([cookie.name, cookie.domain, cookie.path]);
  const normalize = (cookie) => {
    if (!cookie || typeof cookie.name !== "string" || typeof cookie.value !== "string" ||
        typeof cookie.domain !== "string" || cookie.domain.replace(/^\./, "").toLowerCase() !== HOST || cookie.partitionKey ||
        typeof cookie.path !== "string" || !cookie.path.startsWith("/")) throw new Error("Cookie fora do escopo do SoftExpert.");
    const hostOnly = cookie.hostOnly ?? !cookie.domain.startsWith(".");
    const session = cookie.session ?? cookie.expirationDate === undefined;
    const sameSite = cookie.sameSite || "unspecified";
    if (!["unspecified", "no_restriction", "lax", "strict"].includes(sameSite)) throw new Error("SameSite inválido.");
    const result = { name: cookie.name, value: cookie.value, domain: hostOnly ? HOST : `.${HOST}`,
      path: cookie.path, secure: !!cookie.secure, httpOnly: !!cookie.httpOnly, hostOnly: !!hostOnly, sameSite, session: !!session };
    if (!session) {
      if (!Number.isFinite(cookie.expirationDate)) throw new Error("Validade inválida.");
      result.expirationDate = cookie.expirationDate;
    }
    return result;
  };
  const snapshot = (cookies) => cookies.map(normalize)
    .filter((cookie) => cookie.session || cookie.expirationDate > Date.now() / 1000)
    .sort((a, b) => key(a).localeCompare(key(b)));
  const read = async (api, storeId = "0") => snapshot((await api.getAll({ domain: HOST, storeId }))
    .filter((cookie) => cookie.domain.replace(/^\./, "").toLowerCase() === HOST && !cookie.partitionKey));
  const details = (cookie, storeId = "0") => {
    const result = { url: ORIGIN + cookie.path, name: cookie.name, value: cookie.value, path: cookie.path,
      secure: cookie.secure, httpOnly: cookie.httpOnly, sameSite: cookie.sameSite, storeId };
    if (!cookie.hostOnly) result.domain = cookie.domain;
    if (!cookie.session) result.expirationDate = cookie.expirationDate;
    return result;
  };
  const equal = (a, b) => JSON.stringify(a) === JSON.stringify(b);
  async function apply(api, desired, sent, storeId = "0") {
    const target = new Map(snapshot(desired).map((cookie) => [key(cookie), cookie]));
    const before = new Map(snapshot(sent).map((cookie) => [key(cookie), cookie]));
    const current = new Map((await read(api, storeId)).map((cookie) => [key(cookie), cookie]));
    let changed = 0;
    for (const id of new Set([...current.keys(), ...target.keys()])) {
      const old = current.get(id), next = target.get(id);
      // Uma resposta HTTP recebida durante a troca tem prioridade sobre uma cópia atrasada.
      if (equal(old, next) || !equal(old, before.get(id))) continue;
      if (next) {
        if (!await api.set(details(next, storeId))) throw new Error("O navegador não aceitou um cookie da sessão.");
      } else {
        // Exclusão por cookies.set mantém domínio/path exatos, inclusive host-only.
        const expired = details(old, storeId);
        expired.expirationDate = 1;
        await api.set(expired);
      }
      changed++;
    }
    return changed;
  }
  return { HOST, ORIGIN, MATCH_PATTERN, BASE_URL: site.href.replace(/\/$/, ""), key, normalize, snapshot, read, details, apply };
  }
  const api = { createScope };
  if (typeof module === "object" && module.exports) module.exports = api;
  else root.CookieBridge = api;
})(globalThis);
