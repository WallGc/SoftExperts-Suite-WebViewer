## Novidades v1.11.0

### 🔧 Configurações
- **Removida** seção "Pesquisa em segundo plano" da aba Integrações com IA — interface mais limpa
- **Melhorado** design da janela de configurações: cards organizados, menos texto solto
- **Responsividade corrigida** em janelas menores: navegação sem sobreposição do indicador da extensão, campos dos atalhos com estilo consistente e cartões de IA reorganizados conforme a largura
- Ícones oficiais em SVG para Claude, ChatGPT e OpenBot, disponíveis offline
- Ao trocar de seção, o conteúdo volta ao topo; ações de desconexão preservam o foco no cartão correspondente

### 🤖 Integrações com IA (Claude / ChatGPT)
- **Detecção robusta** do `config.toml` do ChatGPT no Windows (5 fallbacks: `CODEX_HOME`, `~/.codex`, `%APPDATA%\Codex`, `%LOCALAPPDATA%\Codex`, padrão)
- **Botão "Reiniciar ChatGPT"** aparece automaticamente quando o ChatGPT está conectado
- **Reinicialização automática** do ChatGPT Desktop ao conectar (via WMI + taskkill/respawn)
- Mensagem de status mostra o caminho exato do `config.toml` detectado

### 🤖 OpenBot
- Cadastro de servidor MCP local por stdio, com comando, argumentos e pasta de trabalho exibidos nas configurações
- Estado de conexão atualizado enquanto o processo MCP está ativo
- Revogação independente do OpenBot, preservando as outras integrações
- O cadastro local permanece válido após atualizações do WebViewer

### 🔄 Sistema de Atualização Nativo
- **Nova janela nativa** (WebView2 + Ruby) acompanha a atualização com **barra de progresso** (0–100% e bytes baixados)
- **Verificação nativa** via GitHub API (sem PowerShell)
- **Download nativo** com `Net::HTTP` + callback de progresso
- **Instalação** via PowerShell existente (extração atômica, version switching, shortcuts, registro)
- Progresso transmitido em tempo real para janela de update e configurações
- Downloads seguem os redirecionamentos do GitHub; o instalador reaproveita o pacote validado, preservando a confirmação do usuário

### 📦 Arquivos da Release
- `SESuite-WebViewer-windows-x64.zip` — Pacote do aplicativo para o atualizador
- `SESuite-WebViewer-windows-x64.zip.sha256` — Checksum SHA-256
- `SESuite-WebViewer-Setup.exe` — Instalador completo
- `Extensoes-Navegadores.zip` — Extensões Edge/Firefox para sessão compartilhada

### 🛠️ Interno
- `app_update.rb` reescrito com callbacks de progresso thread-safe
- Novos: `lib/update_window.rb`, `lib/viewer/update.html`, `lib/viewer/update.js`
- `lib/ai_setup.rb`: `resolve_chatgpt_config_path`, `restart_chatgpt_if_running`
- `lib/browser.rb`: suporte a `UpdateWindow`
