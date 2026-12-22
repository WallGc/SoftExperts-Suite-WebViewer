(() => {
  const $ = (id) => document.getElementById(id);
  let nextRequest = 0, busy = false;
  const pending = new Map();
  function request(action) {
    return new Promise((resolve, reject) => {
      const id = ++nextRequest;
      const timeout = setTimeout(() => { pending.delete(id); reject(new Error('O aplicativo não respondeu.')); }, 20000);
      pending.set(id, {resolve, reject, timeout});
      window.chrome.webview.postMessage({type: 'update', action, request: id});
    });
  }
  function render(state) {
    busy = !!state.busy;
    if (state.version) $('version-badge').textContent = 'v' + state.version;
    $('btn-install').hidden = busy || state.status !== 'available';
    $('btn-check').hidden = busy;
    const messages = {
      checking: 'Verificando atualizações…', installing: 'Preparando instalação…',
      downloading: 'Baixando atualização…', available: 'Versão ' + state.version + ' disponível. Clique em Instalar atualização para continuar.',
      current: 'Você já está na versão mais recente.',
      ready: 'Versão ' + state.version + ' instalada. Feche todas as janelas e abra o app novamente.',
      unavailable: 'A atualização está disponível na versão instalada do aplicativo.',
      error: state.error || 'Não foi possível concluir a atualização.'
    };
    $('status').textContent = messages[state.status] || 'Pronto para verificar atualizações.';
    $('status').className = 'status ' + (state.status === 'ready' || state.status === 'current' ? 'success' : state.status);
  }
  async function start(action) {
    if (busy) return;
    render({status: action === 'install' ? 'installing' : 'checking', busy: true});
    try { render((await request(action)).state); }
    catch (error) { render({status: 'error', error: error.message}); }
  }
  window.chrome.webview.addEventListener('message', ({data}) => {
    if (data?.type === 'update') {
      const call = pending.get(data.request);
      if (!call) return;
      clearTimeout(call.timeout); pending.delete(data.request);
      data.ok ? call.resolve(data) : call.reject(new Error(data.error || 'Falha na operação.'));
    } else if (data?.type === 'update_progress') {
      const p = data.progress;
      render({status: p.status, version: p.version, busy: !p.done});
      const percent = Math.max(0, Math.min(100, Number(p.percent) || 0));
      $('progress-fill').style.width = percent + '%';
      document.querySelector('[role=progressbar]').setAttribute('aria-valuenow', percent);
      $('progress-percent').textContent = percent + '%';
      $('progress-label').textContent = p.done ? 'Concluído' : 'Em andamento';
      if (p.message) $('status').textContent = p.message;
    } else if (data?.type === 'update_status') {
      render(data.update);
    } else if (data?.type === 'update_request') {
      start(data.action);
    }
  });
  $('btn-install').onclick = () => start('install');
  $('btn-check').onclick = () => start('check');
  $('btn-close').onclick = () => window.chrome.webview.postMessage({type: 'update', action: 'close', request: 0});
  request('ready').then(result => {
    render(result.state);
    if (result.auto_install) start('install');
    else if (result.auto_check) start('check');
  }).catch(error => render({status: 'error', error: error.message}));
})();
