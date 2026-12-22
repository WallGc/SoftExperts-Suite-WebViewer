# SE Suite WebViewer

SoftExpert Suite em um aplicativo Windows, com abas, documentos integrados e conexão com IA.

**[Baixar para Windows](https://github.com/WallGc/SoftExperts-Suite-WebViewer/releases/latest)** · [Integrações com IA](docs/AI-CONNECTOR.md)

## Começar

1. Baixe e execute o instalador.
2. Informe o endereço do SE Suite da sua organização.
3. Entre com seu usuário habitual.

Requer **Windows 10/11 x64**, **Microsoft Edge WebView2** e **SE Suite 3.0.x**. Conecte-se à rede ou VPN da organização quando necessário.

## Recursos

- **Abas e painéis:** visualize até três páginas lado a lado.
- **Modo FAST:** leia documentos no aplicativo, baixe os originais e exporte Word para PDF, conforme as permissões do SE Suite.
- **Atalhos:** personalize os links; use `Ctrl+1…9` na aba atual ou `Ctrl+Alt+1…9` em uma nova aba.
- **Claude, ChatGPT e OpenBot:** consulte documentos da DC010 e workflows da WF022 em segundo plano, com filtros e metadados, verificando a sessão a cada operação. Leia arquivos da DC010, formulários e anexos da WF022 e, quando pedir, baixe o original ou o PDF.
- **Bandeja:** mantenha o conector ativo ao fechar a janela e clique no ícone para voltar.
- **Atualizações:** receba o aviso no aplicativo e confirme quando quiser instalar.

Configure tudo em **Configurações**. Para cadastrar o servidor MCP local do OpenBot, siga as instruções em [Integrações com IA](docs/AI-CONNECTOR.md#openbot). Arquivos DOC e exportação para PDF exigem Word; arquivos XLS exigem Excel.

## Desenvolvimento

Com Ruby x64 instalado, execute na pasta do projeto:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\download.ps1
powershell -ExecutionPolicy Bypass -File .\scripts\install-dependencies.ps1
ruby app.rb
```

[Notas das versões](https://github.com/WallGc/SoftExperts-Suite-WebViewer/releases) · [Guia de publicação](docs/RELEASES.md)
