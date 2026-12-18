# Instalação por usuário e GitHub Releases

Uma release é uma versão publicada do programa, associada a uma tag como `v1.2.0`.
Ela contém os arquivos que o usuário baixa. Enviar código para `main` não publica uma
atualização: é preciso gerar e publicar outra release. O atualizador considera apenas
releases estáveis publicadas, ignorando rascunhos e pré-lançamentos.

## O que o usuário instala

O arquivo para o usuário é `SESuite-WebViewer-Setup.exe`. Ele inclui Ruby, WebView2Loader,
`config.json` padrão, os recursos das extensões Chromium/Firefox e o host nativo.
O Windows precisa ter o WebView2 Runtime; o loader incluído não substitui esse runtime.
Não são necessários Ruby nem ferramentas de desenvolvimento no computador de destino.

Na primeira abertura, uma janela nativa solicita o endereço web do SE Suite antes de
carregar o navegador, criar o perfil ou iniciar os logs. Cancelar encerra a execução.
Depois de salvar o endereço, o WebViewer é iniciado. Nas aberturas seguintes, a
configuração existente permite entrar diretamente no aplicativo. O pacote público não
contém endereço de organização. O app aceita a raiz ou o link de login, salva a base em
`site.local.json` e usa esse valor nos menus e na ponte de sessão. A tela pode ser reaberta
por **Configurações > Geral** (botão **Configurações** na barra superior). Uma troca de servidor exige
encerrar o app em **Sair**, no menu do ícone da bandeja, e reabrir, preservando o escopo da sessão que já estava em uso.

Ao abrir o `SESuite-WebViewer-Setup.exe`, um assistente pergunta a **pasta de instalação**
(padrão `%LOCALAPPDATA%\Programs\SE Suite WebViewer`; **Procurar...** cria a subpasta
`SE Suite WebViewer` se a pasta escolhida já tiver arquivos) e oferece atalho na área de
trabalho, o comando no terminal e a abertura do app ao concluir. A pasta precisa estar
vazia (ou ser uma instalação existente) e permitir gravação pelo usuário, sem administrador:
`C:\Program Files` é recusado com uma mensagem explicativa. Ao final, a tela mostra onde
os arquivos ficaram e tem o botão **Abrir pasta**. Se já houver uma instalação, o assistente
a reconhece (pela entrada de desinstalação ou pelo local antigo `%LOCALAPPDATA%\SESuiteWebViewer\App`)
e a atualiza no mesmo lugar. Depois de instalado, **Configurações > Aplicativo > Abrir pasta** abre a pasta.

O atalho **SE Suite WebViewer** fica direto em "Todos os aplicativos" do menu Iniciar.
Ele aparece na pesquisa e pode ser fixado no Início ou na barra de tarefas. *Atualizar* e
*Desinstalar* ficam na subpasta `SE Suite WebViewer`. O atalho e o processo do app usam o
mesmo AppUserModelID (`SESuiteWebViewer.App`), então a janela aberta se agrupa com o ícone
fixado, e fixar a janela aberta fixa o launcher estável `bin\sesuite-webviewer.exe`, que
sobrevive às atualizações. O app também aparece em **Configurações > Aplicativos > Aplicativos instalados**.
O comando `sesuite-webviewer` no terminal é opcional (desmarcado por padrão no assistente);
`sesuite-webviewer --update` verifica atualizações e `--uninstall` remove o aplicativo preservando dados pessoais.

Não há solicitação de administrador. Conforme autorizado, as únicas gravações no registro
são no usuário atual: `HKCU\Environment\Path` (somente se o comando no terminal for escolhido), App Paths, entrada de desinstalação e,
quando o usuário prepara a extensão, NativeMessagingHosts. Não se alteram HKLM nem políticas
de navegador. O PATH permanente e Native Messaging no Windows dependem de registro.

Há um modo alternativo `SESuite-WebViewer-Setup.exe -NoRegistry`: cria os arquivos e atalhos, mas
não adiciona PATH persistente nem registra o app na lista de desinstalação; a integração
Native Messaging fica indisponível. A escolha é mantida nas atualizações.
Para execução automatizada, `--silent` dispensa o assistente e instala direto:
`SESuite-WebViewer-Setup.exe --silent -InstallRoot "D:\Apps\SE Suite WebViewer" -DesktopShortcut -Launch`.
Sem `-InstallRoot`, usa a instalação existente ou o padrão. No modo silencioso, o PATH continua
ativado por padrão (como até a 1.5.x); `-NoPath` desativa e `-AddToPath` ativa. O código de saída é zero no
sucesso e diferente de zero em caso de falha. As opções escolhidas ficam em `installation.json`
e são mantidas pelas atualizações.

## Arquivos e atualização

```text
<pasta escolhida na instalação>\
  bin\sesuite-webviewer.exe          launcher e comando no PATH
  config.json               configuração do usuário
  config.local.json         preferências locais opcionais
  site.local.json           endereço do SE Suite escolhido pelo usuário
  browser_data\             sessão e preferências
  logs\
  current.txt               versão selecionada
  current.previous          versão selecionada antes da última troca
  installation.json         identidade, registro e opções (atalho, PATH)
  versions\1.2.0\           arquivos imutáveis da versão
  versions\1.3.0\           versão seguinte
```

O instalador copia o padrão somente se `config.json` ainda não existir. Atualizações não
sobrescrevem customizações, sessão ou logs. Novas opções ausentes no config usam os padrões
do app. Para migrar de uma cópia portátil, encerre o app (**Sair** na bandeja) e copie seu `config.json`,
`site.local.json`, `config.local.json`, `browser_data` e, se desejar, `logs` para a raiz acima
antes de abrir o instalado. Os arquivos locais são opcionais quando ainda não existirem.

Ao iniciar, o app consulta `/repos/WallGc/SoftExperts-Suite-WebViewer/releases/latest`
em segundo plano. Ao encontrar versão maior, mostra **Atualizar aplicativo** na barra superior,
antes de Normal/Fast. A verificação não baixa nem instala o pacote. O usuário clica no botão
e confirma **Sim** para baixar o ZIP e seu SHA-256; só então o atualizador valida a integridade,
o repositório, a versão e os caminhos do pacote. A seleção da versão muda somente depois
da preparação. Janelas abertas continuam no executável anterior. Feche todas e reabra
para usar a versão nova. Falhas de download ou validação preservam a versão selecionada.
Um bloqueio de arquivo impede duas instalações simultâneas.

O resultado fica em `update-status.json`; a verificação manual mostra uma mensagem.
`"Check Updates": false` no config instalado desativa a consulta automática.
Versões anteriores são conservadas para não remover executáveis em uso. Para voltar
manualmente, encerre o app (**Sair** na bandeja) e coloque em `current.txt` a versão desejada que ainda exista
em `versions`. A versão seguinte só será instalada depois de uma nova confirmação.

O SHA-256 detecta corrupção e inconsistência dos arquivos; ele não é uma assinatura
de código independente do GitHub. O instalador gerado ainda não tem certificado Authenticode.
O Windows pode apresentar um aviso de editor desconhecido. Esta implementação consulta
releases públicas; não embute tokens e não oferece atualização de repositório privado.

## Extensões

Na primeira utilização, abra **Configurações > Extensão do navegador**, prepare a instalação e
confirme o carregamento no navegador. O instalador não pode confirmar essa permissão pelo usuário.

No popup da extensão, clique em **Autorizar acesso ao SE Suite** e confirme a permissão
para o servidor configurado. Os manifestos públicos declaram hosts opcionais HTTP/HTTPS;
isso permite solicitar um servidor descoberto em tempo de execução, sem conceder acesso
a todos os sites na instalação. A extensão consulta o servidor por Native Messaging,
verifica a autorização e só então lê cookies daquele host. A ponte também valida a origem
de cada troca, recusando uma extensão com configuração anterior. Cookies do domínio pai
e de outros subdomínios continuam fora do escopo.

Ao iniciar uma versão nova do app, os arquivos das extensões já preparadas são atualizados
no mesmo caminho. O host usa nomes por hash para não sobrescrever um processo em uso.
A extensão a partir de 1.2 consulta seu manifesto local a cada minuto enquanto está ativa
e solicita `runtime.reload()` quando a versão muda. Se o navegador não recarregar, use
**Recarregar** na página de extensões. Quem ainda usa a extensão 1.1 precisa recarregá-la
manualmente uma vez para começar a usar essa lógica. Não são modificados os arquivos de
preferências ou as políticas dos navegadores.

Firefox comum exige assinatura Mozilla para instalação permanente. O pacote não assinado
continua sendo para carga temporária; uma release do GitHub não remove essa exigência.
Distribuição e atualização totalmente gerenciadas pelo navegador exigem publicação na
loja correspondente ou uma política corporativa apropriada, fora desta instalação local.

## Primeiro envio ao GitHub

Esta cópia local foi recebida sem `.git`. O repositório informado já contém um `LICENSE`.
Para preservar esse arquivo e o histórico remoto, clone o repositório em uma pasta nova
e copie para ela somente os arquivos públicos do projeto, incluindo `.gitignore`.
Sessões, logs e configurações locais ficam na pasta original. Depois da cópia e da revisão:

```powershell
git clone https://github.com/WallGc/SoftExperts-Suite-WebViewer.git SESuite-publicacao
cd SESuite-publicacao
# Copie os arquivos publicos auditados para esta pasta antes de continuar.
git add .
git diff --cached --stat
git commit -m "Add per-user installer and GitHub release updates"
git push -u origin main
git tag v1.5.1
git push origin v1.5.1
```

O `.gitignore` exclui dados de navegação, logs, pacotes, executáveis, DLLs baixadas, `dist`,
`site.local.json`, `config.local.json`, credenciais e configurações locais de ferramentas.
O `config.json` é o padrão público e deve continuar versionado. Os builds copiam apenas
os recursos necessários e nunca carregam o endereço local durante o empacotamento.
Os arquivos `tools/fixtures/teste.doc` e `teste.xls` contêm apenas exemplos de teste;
os metadados de autor foram neutralizados para publicação.

No GitHub, abra **Actions > Windows Release** e acompanhe o build. O workflow executa
testes, compila em Windows e cria uma **release em rascunho** com estes anexos:

| Anexo | Finalidade |
|---|---|
| `SESuite-WebViewer-Setup.exe` | instalação inicial |
| `SESuite-WebViewer-windows-x64.zip` | pacote consumido pelo atualizador |
| `SESuite-WebViewer-windows-x64.zip.sha256` | integridade do pacote |
| `Extensoes-Navegadores.zip` | distribuição manual das extensões |

Abra **Releases**, revise o rascunho e clique em **Publish release** sem marcar como
pré-lançamento. O atualizador passa a enxergá-la após a publicação. Os arquivos
“Source code” que o GitHub gera sozinho não substituem o ZIP do aplicativo.

## Publicar as próximas versões

1. Atualize a versão, por exemplo `1.6.0`, em `release.json`, nos dois `manifest.json`
   de extensão e em `EXTENSION_VERSION` de `lib/session_bridge.rb`. O build exige que coincidam.
   Escreva as notas em `docs/releases/v1.6.0.md`; o workflow as usa no rascunho.
2. Envie as alterações para `main` e crie/envie a tag correspondente, por exemplo `v1.6.0`.
3. Aguarde o workflow e publique o rascunho com todos os anexos.

Exemplo após atualizar os quatro arquivos de versão para `1.6.0`:

```powershell
git add .
git commit -m "Release 1.6.0"
git push origin main
git tag v1.6.0
git push origin v1.6.0
```

O envio de código para `main` não dispara a distribuição. A tag dispara o workflow;
o clique em **Publish release**, com a versão estável definida como mais recente,
torna os anexos visíveis para o atualizador. O usuário instalado consulta essa release
ao abrir o app ou usar **Configurações > Aplicativo > Verificar atualizações agora**. O botão
**Atualizar aplicativo** informa a disponibilidade. Somente após o usuário clicar e confirmar,
o app baixa o pacote completo, valida o SHA-256 e prepara a nova versão. Fechar todas as janelas e
reabrir ativa a atualização e atualiza os arquivos das extensões já preparadas.
O usuário final não precisa ter Git, Ruby ou este repositório no computador.

Cada tag deve representar uma versão nova. Não substitua anexos de uma release que já
foi distribuída. Para repetir apenas um build local, use `-Force`.

Também é possível gerar localmente e anexar os quatro arquivos a uma release criada no GitHub:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\build-release.ps1
```

O build lê o repositório e a versão de `release.json`. Os parâmetros `-Repository dono/repo`
e `-Version 1.5.0` permitem substituí-los; as versões das extensões precisam acompanhar.
Os artefatos ficam em `dist\release-<versão>`. Para desenvolvimento, os scripts de build
portátil continuam em `scripts/` e o host nativo fica em `lib/native/session_host.rb`.
