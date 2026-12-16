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
- **Atalhos e split**: editar e reordenar até nove atalhos e configurar/remover os links de cada painel.
- **Extensão do navegador**: instalação e estado da extensão em cada navegador.
- **Aplicativo**: verificação automática de novas versões, atualização com confirmação, pasta do aplicativo e
  limpeza das permissões salvas.

**Abrir no navegador** leva a página com a sua sessão para o navegador padrão e por isso
depende da extensão. Sem ela, o botão aparece opaco, e o tooltip leva direto à configuração.
Quando a página aberta contém um iframe, um botão fixo no canto inferior direito permite
abri-lo em uma nova guia do navegador. O mesmo vale para **Opções > Iframe no Navegador**
(Ctrl+P), que fica desabilitado em páginas sem iframe. Esse recurso não exige a extensão.


## FAST, atalhos e painéis

No modo FAST, documentos DOC e DOCX são convertidos em segundo plano para visualização,
preservando margens, cabeçalhos e paginação. Sem Word, DOCX usa o leitor HTML de reserva.
DOC e exportação para PDF exigem Word; XLS exige Excel. A conversão não abre console.
Planilhas mantêm abas, formatos numéricos, mesclagens, larguras, alturas e estilos das células.

Durante o download e o preparo de arquivos no FAST, a mensagem **Aguarde.....** e um
indicador de carregamento aparecem na barra de abas. O aviso some ao concluir ou em caso de erro.

A conversão Word atualiza apenas os campos DOCVARIABLE necessários do Suite e evita
recalcular a paginação duas vezes. Prévias idênticas são reutilizadas em um cache privado
do processo (até 256 MB), invalidado por alterações do arquivo, variáveis ou senha e
removido ao encerrar o aplicativo. O download sempre usa os bytes originais, sem conversão.

Pacotes ZIP recebidos do Suite mostram uma lista de arquivos, omitindo os auxiliares INI e EXP. Escolha um item e use **Baixar**
para salvar esse original sem ZIP, quando o Suite permitir download. **Exportar**, ao lado de
Baixar, cria um PDF apenas para documentos Word; o bloqueio do original continua respeitado.

O menu **Atalhos** começa com DC010, WF003, WF022, PL001, TR009, TR007 e TR012.
**Ctrl+1…9** substitui a página da aba atual; **Ctrl+Alt+1…9** abre uma nova aba.
A ordem pode ser alterada em **Configurações > Atalhos e split**.

A estrela ao lado do **+** adiciona a página atual ou o link de um painel aos favoritos do split.
O split principal e o secundário têm listas independentes; o secundário abre um terceiro painel
menor. Ambos podem permanecer abertos junto com a origem e ser redimensionados ou fechados
separadamente. Remova uma linha nas configurações para deixar de encaminhar esse link ao split.

## Verificação em segundo plano

```powershell
ruby tools/selftest.rb --background
ruby tools/reader-files-test.rb
ruby tools/office-convert-test.rb
ruby tools/hidden-process-test.rb
node tools/excel-format-test.js
```

O selftest usa servidor, sessão, preferências e arquivos temporários próprios. Com
`--background`, suas janelas ficam ocultas e os lançadores do Suite são simulados.
Quando instalados, Word e Excel são testados em instâncias invisíveis próprias.


Quando houver uma atualização disponível, **Atualizar aplicativo** aparece na barra superior,
antes de Normal/Fast, e em **Configurações > Aplicativo**. A verificação automática apenas
avisa: o download e a instalação exigem clicar no botão e confirmar **Sim**. Escolher **Não**
adia a atualização e mantém o aviso. Ao concluir, o app informa que é preciso fechar todas as
janelas e abrir novamente para usar a nova versão. O botão Atualizar/F5 continua recarregando a página.
