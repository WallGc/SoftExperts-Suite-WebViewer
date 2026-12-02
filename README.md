# SE Suite WebViewer

Aplicação para Windows que permite acessar o SoftExpert Suite em uma janela própria,
com abas e visualização de documentos.

**Esta aplicação não substitui, não instala e não sobrescreve o SoftExpert Suite.**
É necessário que sua organização já possua o produto da SoftExpert e que você tenha
um usuário com permissão para acessá-lo.

## Executar localmente

Você precisa de Windows 10 ou 11 de 64 bits, Ruby x64 e Microsoft Edge WebView2 Runtime.

Abra o PowerShell na pasta do projeto. Na primeira execução, baixe o componente necessário:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\download.ps1
```

Depois, inicie a aplicação:

```powershell
ruby app.rb
```

Na primeira abertura, uma janela de configuração solicita o endereço do SE Suite da sua
organização. Cole o link de acesso e clique em **Salvar e abrir SE Suite**. O WebViewer
será iniciado após salvar essa configuração; nas próximas aberturas, ele abrirá diretamente.

Entre com suas credenciais habituais do SoftExpert Suite. É necessário estar conectado
à rede ou à VPN da organização quando o servidor exigir esse acesso.

Para alterar o endereço depois, use **Configurações > Geral** (botão **Configurações** na barra superior) e reabra
o aplicativo. Suas configurações e sua sessão ficam salvas apenas no computador local.

O botão **Configurações** na barra superior abre uma janela própria com:

- **Geral**: endereço do SE Suite e modo de abertura de documentos (Normal ou Fast).
- **Extensão do navegador**: instalação e estado da extensão em cada navegador.
- **Aplicativo**: atualização automática, verificação manual, pasta do aplicativo e
  limpeza das permissões salvas.

**Abrir no navegador** leva a página com a sua sessão para o navegador padrão e por isso
depende da extensão. Sem ela, o botão aparece opaco, e o tooltip leva direto à configuração.
Quando a página aberta contém um iframe, um botão fixo no canto inferior direito permite
abri-lo em uma nova guia do navegador. O mesmo vale para **Opções > Iframe no Navegador**
(Ctrl+P), que fica desabilitado em páginas sem iframe. Esse recurso não exige a extensão.
