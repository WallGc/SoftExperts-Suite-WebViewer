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

Para alterar o endereço depois, use **Opções > Configurar endereço do SE Suite** e reabra
o aplicativo. Suas configurações e sua sessão ficam salvas apenas no computador local.
