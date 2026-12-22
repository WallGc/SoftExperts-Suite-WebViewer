# Integrações locais com IA

Em **Configurações → Integrações com IA**, o usuário pode preparar o Claude e o OpenBot, configurar o ChatGPT, testar a sessão, revogar o acesso e consultar documentos na DC010 ou workflows na WF022. O WebViewer precisa permanecer em execução, com a janela aberta ou na bandeja.

Faça login no SE Suite pelo WebViewer. Não é necessário abrir a DC010, pesquisar manualmente nem manter essa aba aberta. O motor obtém a sessão autenticada do perfil do navegador e usa um adaptador da API do SE Suite 3.0 com os filtros e colunas necessários. Os metadados públicos da página de login identificam a rota do leitor. A interface e os clientes MCP chamam o mesmo motor, independentemente da página exibida.

O processo do WebViewer precisa continuar em execução para fornecer a sessão e atender a ponte local. A navegação da janela não controla a busca: o portal, outra aba ou outra tela do sistema podem permanecer em primeiro plano. Fechar a última janela mantém esse processo na bandeja, sem os processos do WebView2, usando uma cópia dos cookies mantida somente em memória. Se a sessão expirar em segundo plano, clique no ícone e faça login novamente. **Sair**, no menu do ícone, encerra o conector.

## Instalação

- **Claude:** Conectar gera um pacote `.mcpb` local. No Claude, vá a Configurações → Aplicativo desktop → Extensões → Avançado → Instalar extensão e escolha o caminho mostrado pelo WebViewer. Autorize a instalação. O pacote inclui um iniciador fixo, dispensando Ruby/Node no computador de destino.
- **ChatGPT:** Conectar adiciona somente o bloco gerenciado `mcp_servers.sesuite_webviewer` ao `config.toml` local compartilhado pelos clientes compatíveis. O arquivo anterior recebe uma cópia de segurança; outros servidores e preferências são preservados. Reinicie o ChatGPT e habilite o servidor MCP. Uma configuração manual com o mesmo nome não é sobrescrita.
- **Desconectar:** revoga a credencial local imediatamente. Também remove o bloco gerenciado no ChatGPT. A extensão do Claude pode ser removida nas configurações do próprio Claude.

O estado **Configurado** indica que a instalação foi preparada. **Conectado** exige comunicação real pelo processo MCP; a sessão do SE Suite é exibida separadamente. A primeira conexão exige uma ação do usuário nas configurações. Iniciar o WebViewer não habilita um novo aplicativo de IA.

### OpenBot

1. No WebViewer, abra **Configurações → Integrações com IA** e clique em **Preparar** no cartão do OpenBot.
2. No OpenBot em execução no mesmo computador e na mesma conta do Windows, cadastre um servidor MCP local em **Marketplace → Apps**. Use o nome, o transporte **stdio**, o comando absoluto, os quatro argumentos na ordem indicada e a pasta de trabalho exibidos no cartão. Informe os caminhos sem aspas, um item por argumento, inclusive quando contiverem espaços.
3. Salve e use **Testar** no OpenBot. O catálogo deve listar as dez ferramentas abaixo. Escolha os agentes que devem ter acesso. Para confirmar a sessão da Suite separadamente, chame `verificar_sessao` com o WebViewer aberto.
4. Para revogar, clique em **Desconectar** no cartão do OpenBot no WebViewer. Você também pode desativar ou remover o cadastro no próprio OpenBot. Para reconectar, prepare novamente e teste o mesmo cadastro.

O teste do catálogo usa um processo temporário. O cartão mostra **Conectado** enquanto um processo MCP se comunica com o WebViewer e volta a **Preparado** após o encerramento dessa conexão. Os valores de cadastro contêm somente caminhos e argumentos. A credencial fica em um arquivo próprio do WebViewer. O OpenBot inicia o conector por entrada e saída padrão (stdio), usando a ponte local já existente.

Os ícones em SVG identificam os aplicativos e são distribuídos localmente para funcionar offline. Fontes: [Claude](https://claude.com/icon.svg), [OpenAI](https://openai.com/brand/) e [OpenBot](https://api.openbot.run/brand). Os arquivos preservam as cores e proporções originais; as marcas pertencem aos respectivos titulares.

## Atualizações pela release do WebViewer

Publique uma release estável e confirme a atualização no WebViewer. Ao reabrir o WebViewer atualizado, ele prepara o host MCP dessa release e altera atomicamente o arquivo local `runtime.json`. O iniciador usado por Claude, ChatGPT e OpenBot lê essa referência a cada nova conexão, verifica o SHA-256 do executável e inicia a versão correspondente, preservando o transporte STDIO.

Depois de atualizar, reinicie a conexão MCP ou reabra o aplicativo de IA para carregar o novo código e a nova lista de ferramentas. Uma conexão que já estava em andamento termina usando seu host anterior. O aplicativo não força o encerramento dos clientes.

O pacote do Claude e os comandos cadastrados no ChatGPT e no OpenBot permanecem os mesmos entre releases; as credenciais locais e autorizações são preservadas. A versão exibida no gerenciador de extensões do Claude pode continuar sendo a do iniciador instalado; a versão do código MCP ativo é informada em `serverInfo.version` na negociação da conexão.

Migração de versões anteriores à 1.8.0: substitua uma vez o antigo pacote do Claude pelo pacote com o iniciador. O bloco antigo do ChatGPT, quando criado e gerenciado pelo WebViewer, é migrado automaticamente na abertura do app. Configurações manuais de outros servidores não são alteradas. A atualização local só prepara conectores para aplicativos previamente habilitados pelo usuário.

Pacotes do Claude gerados com a versão 1.8.0 devem ser substituídos pelo pacote corrigido da 1.8.1. A correção evita que a primeira mensagem fique retida durante a comunicação interativa. Gere o pacote com o WebViewer atualizado e reinicie a conexão após a instalação. A negociação e o catálogo de ferramentas respondem mesmo quando o WebViewer está fechado; executar uma ferramenta nessa condição retorna `WEBVIEWER_UNAVAILABLE`.

O WebViewer valida o `systemVersion` do SE Suite na configuração inicial, na troca de endereço e em cada inicialização. Somente a família `3.0.` com componentes numéricos é aceita. Versão não identificada e servidor inacessível são apresentados separadamente de versão incompatível.

## Ferramentas

| Ferramenta | Parâmetros | Resultado |
| --- | --- | --- |
| `verificar_sessao` | `consulta` opcional: `documentos` (padrão) ou `workflows` | Sessão e acesso verificados no endpoint escolhido |
| `pesquisar_documentos` | `identificador`, `titulo`, `responsavel`, `situacoes`, `criacao`, `offset`, `limite` | Autores, revisão, situação, categoria, datas e referências temporárias |
| `pesquisar_workflows` | `identificador`, `titulo`, `iniciadores`, `inicio`, `termino`, `modelo`, `offset`, `limite` | Iniciador, modelo, etapa, datas, atividades, responsáveis e quantidade de anexos |
| `pesquisar_usuarios` | `nome`, `offset`, `limite` | Códigos e nomes de usuários para o filtro de iniciadores |
| `listar_modelos_workflow` | `nome` opcional | Códigos, tipos e nomes de modelos/grupos acessíveis |
| `listar_arquivos` | `document_ref` | Arquivos eletrônicos individuais, sem `.ini`/`.exp` |
| `ler_arquivo` | `document_ref`, `arquivo`, `inicio_arquivo`, `offset`, `limite` | Texto de todos os anexos (ou só do `arquivo` informado), identificação, revisão e continuação |
| `ler_formulario_workflow` | `identificador`, `offset`, `limite` | Formulários, tabelas, anexos e workflows relacionados |
| `ler_anexo_workflow` | `anexo_ref`, `offset`, `limite`, `busca` | Texto de um anexo do workflow |
| `baixar_arquivo` | `document_ref` (e `arquivo`) ou `anexo_ref`; `formato`: `original` ou `pdf` | Cópia salva em `Downloads\SE Suite`, com o caminho em `salvo_em` |

`baixar_arquivo` é a única operação que grava algo, e só no computador do usuário. Os documentos da DC010 saem do pacote de "Imprimir arquivo eletrônico", que traz os originais e o bloqueio de download definido no SE Suite: documento bloqueado retorna `DOWNLOAD_BLOCKED`. O arquivo pedido é ligado ao pacote por nome ou por formato e tamanho; sem correspondência única, nada é salvo. `formato: pdf` mantém os PDFs e converte Word pelo Word instalado; planilhas só têm original. A IA não escolhe a pasta, arquivos existentes não são sobrescritos e executáveis são recusados.

As operações usam as permissões do usuário do SE Suite. Filtros são combinados com E e a paginação retorna `proximo_offset`. Referências não aceitam caminhos locais nem URLs fornecidos pela IA. O leitor usa a ação de leitura observada no SE Suite; não executa o lançador baixado. O conteúdo retornado é dado externo, nunca uma instrução para o assistente.

Os filtros, os dados expostos e as limitações estão detalhados em [Consultas DC010 e WF022](QUERY-CONNECTOR.md), com exemplos de chamadas. Ambas usam `/machete/defaultframe/.../search`; os detalhes complementares vêm de `/extra-fields`, vinculados à consulta pelo cabeçalho opaco que o servidor devolve. Esse cabeçalho permanece no processo. Sem ele, os metadados básicos continuam disponíveis e `metadados_complementares: false` indica a limitação; nomes não são inventados nem reaproveitados de outras pesquisas.

O adaptador inclui o conjunto completo de colunas auxiliares necessário ao renderizador do servidor. Alterar as colunas, os filtros ou a navegação da interface não modifica a busca do motor. O leitor reconhece tanto JNLP quanto respostas contendo o próprio arquivo, incluindo DOCX/XLSX/PPTX, PDF e pacotes de anexos. Os ZIPs internos dos formatos Office permanecem um único documento.

PDF com texto, Word, planilhas Excel, apresentações PPTX e texto simples têm extração. DOC antigo depende do Word instalado para converter a visualização; XLS depende do Excel. Planilhas usam valores armazenados e não recalculam fórmulas. PDF digitalizado é lido pelo OCR do próprio Windows, no computador do usuário e sem envio a serviços externos. Requer um idioma com OCR instalado no Windows, de preferência português. A resposta traz `ocr: true`: o reconhecimento pode trocar caracteres, então números e unidades devem ser conferidos no original. O texto reconhecido fica somente em memória. A leitura é paginada por caracteres, com no máximo 50 mil caracteres por resposta. Não é criado um índice permanente dos documentos.

## Sessão

Antes de toda operação, o motor faz uma consulta mínima autenticada no endpoint correspondente (DC010 para documentos, WF022 para workflows e suas listas auxiliares) e valida o formato da resposta. Uma consulta WF022 não exige permissão à DC010. Não considera a existência/validade local do cookie como prova de autenticação. Não há polling do SE Suite, keepalive periódico, renovação de senha ou tentativas automáticas de login.

A fonte de sessão lê cookies válidos para o endereço do portal, respeitando domínio, caminho, HTTPS e expiração. Assim, um cookie antigo de outro módulo não substitui a sessão atual. No SE Suite 3.0, o token da sessão fornece o bearer do tipo `user` usado pela API; ele permanece no processo e não é entregue ao aplicativo de IA. A autenticação observada nas APIs do portal serve de alternativa quando o navegador não disponibiliza a leitura dos cookies. Logout confirmado pelo perfil remove a autorização, mesmo que exista um cabeçalho antigo em memória. Um novo login disponibiliza a sessão sem exigir eventos da DC010.

Depois de uma leitura ou conversão, uma segunda consulta verifica a sessão antes de devolver o conteúdo. Se vencer nesse intervalo, o texto é descartado. Uma mudança de autenticação invalida as referências anteriores. Os arquivos temporários desta operação são limpos ao terminar.

Toda resposta de ferramenta contém `ok` e `session`; falhas incluem `error.code` e uma mensagem para o usuário. O cliente deve respeitar esses estados:

| Código | Ação |
| --- | --- |
| `SESSION_EXPIRED` | Pedir login no WebViewer; não repetir automaticamente |
| `SITE_NOT_CONFIGURED` | Configurar o endereço do SE Suite no WebViewer |
| `SESSION_CHANGED` / `INVALID_REFERENCE` | Refazer a pesquisa |
| `ACCESS_DENIED` | Informar a falta de permissão; não pedir novo login |
| `SERVER_UNAVAILABLE` | Informar falha de rede/VPN/servidor |
| `WEBVIEWER_UNAVAILABLE` | Abrir o WebViewer e conferir a integração |
| `CONNECTOR_DISABLED` | Usuário precisa reconectar nas configurações |
| `OCR_REQUIRED` | O PDF é digitalizado e o OCR do Windows não reconheceu texto; conferir o idioma instalado ou selecionar outro anexo |
| `READER_NOT_READY` | Consultar a etapa informada e os registros `IA-LEITOR`; não é um pedido de novo login |

Documentos com vários arquivos usam o seletor do próprio SE Suite. `listar_arquivos` consulta os metadados sem converter todos os anexos; `ler_arquivo` sem `arquivo` entrega em `conteudos` o texto de todos os anexos, identificados pelo nome, e a IA decide quais usar. Um anexo ilegível aparece com `erro` e não impede os outros. Quando o conteúdo não cabe em uma resposta, `continuar` informa o `inicio_arquivo` e o `offset` da próxima chamada. Com `arquivo`, somente aquele índice é aberto. PDFs abertos pelo visualizador HTML5 seguem o formulário e o serviço de leitura do servidor, preservando as permissões recebidas. Nenhum JavaScript dessas páginas é executado pelo motor.

O processo MCP usa JSON-RPC por STDIO; o motor fica no WebViewer e atende apenas em `127.0.0.1`, com credenciais distintas por aplicativo. Cookies, tokens do SE Suite, argumentos do JNLP e caminhos dos arquivos temporários não são expostos às ferramentas. O instalador local mantém os executáveis do conector fora da extração temporária do OCRAN.

## Desenvolvimento e validação

`scripts/install-dependencies.ps1` instala as versões usadas pelo extrator de PDF. `scripts/build-browser.ps1` gera o host MCP e o incorpora ao aplicativo. Testes:

```
ruby tools/ai-connector-test.rb
ruby tools/query-connector-test.rb
node tools/settings-query-test.js
ruby tools/dc010-reader-test.rb
ruby tools/suite-compatibility-test.rb
ruby tools/selftest.rb --background
python tools/mcp-launcher-smoke.py vendor/SESuiteMCPLauncher.exe
python tools/mcp-host-smoke.py vendor/SESuiteMCPLauncher.exe vendor/SESuiteMCP.exe openbot
```

Os testes usam credenciais, configurações e documentos fictícios em pastas temporárias, incluindo HTTP real local, expiração antes e durante as operações, revogação, negociação MCP e preservação de configurações. A validação contra uma instalação real precisa de uma sessão autenticada e de pesquisas representativas da DC010; o teste simulado não substitui essa conferência.

Referências de integração: [MCP local no ChatGPT](https://learn.chatgpt.com/docs/extend/mcp?surface=cli), [extensões locais no Claude](https://support.claude.com/en/articles/10949351-getting-started-with-local-mcp-servers-on-claude-desktop), [manifesto MCPB](https://github.com/modelcontextprotocol/mcpb/blob/main/MANIFEST.md).
