# Consultas DC010 e WF022

Implementação baseada nas requisições do log de 21/12/2026 e conferida contra os endpoints autenticados do SE Suite 3.0. Os exemplos abaixo usam dados fictícios. Nenhum log, cookie ou parâmetro de abertura de anexos foi incorporado ao código.

## Filtros identificados no log

| Tela | Campo da API | Filtro observado | Parâmetro do conector |
| --- | --- | --- | --- |
| DC010 | `fgStatus` | `in`, códigos `[1,2,3,6]` | `situacoes` |
| DC010 | `nmAuthor` | `lk`, nome do responsável/autor | `responsavel` |
| DC010 | `recentlyCreated` | `bt`, 06/12/2026 00:00 até 21/12/2026 00:00 no fuso -03:00 | `criacao` |
| WF022 | `nmProcess` | `lk`, título | `titulo` |
| WF022 | `idProcess` | `lk`, identificador | `identificador` |
| WF022 | `starter` | `in`, `%CDUSER%` | `iniciadores: "usuario_atual"` |
| WF022 | `dhStart` | `eq` com `%TODAY%`; `gte` com `%EARLIER_THIS_WEEK%` | `inicio` |
| WF022 | `dhFinish` | `gt`, 31/12/2026 ou 01/12/2026 às 00:00 UTC | `termino` |
| WF022 | `category` | `eq`, processo/modelo de tipo `activity`, sem subprocessos | `modelo` |

Identificador e título da DC010 permanecem disponíveis. O log também contém pesquisa de pessoas por `quickSearch`, usada por `pesquisar_usuarios`. O filtro por iniciadores aceita os códigos dessa pesquisa. A árvore `categories/106?type=process` fornece modelos e grupos para `listar_modelos_workflow`; códigos não são fixados à instalação usada no teste.

A rota observada da DC010 usa o produto 87 e a da WF022 usa o produto 106. O adaptador reconhece a rota de cada tela sem herdar filtros ou colunas da interface. Sem navegação observada, usa as rotas padrão do adaptador (DC010: 87/1100350; WF022: 106/201206302). O módulo/atalho de documentos usa o produto 73, mas isso não define o controlador da consulta: no servidor validado, `73/1100350/search` aceitava a busca e `73/1100350/extra-fields` retornava 403. A rota de consulta correta é usada desde a inicialização, inclusive em segundo plano.

## Chamadas

```json
{
  "responsavel": "Maria",
  "situacoes": [1, 2, 3, 6],
  "criacao": {"inicio": "2026-12-06T00:00:00-03:00", "fim": "2026-12-21T00:00:00-03:00"},
  "limite": 25
}
```

Esse é um argumento de `pesquisar_documentos`. `situacoes` omitido mantém todas as situações permitidas pela API. O período de criação exige as duas extremidades, ordenadas, e usa `recentlyCreated`, como no log. Datas sem horário nesse filtro usam meia-noite no fuso local do WebViewer. Para incluir o dia final inteiro, informe, por exemplo, `2026-12-21T23:59:59.999-03:00`.

```json
{
  "identificador": "CM",
  "iniciadores": "usuario_atual",
  "inicio": {"operador": "gte", "periodo": "inicio_semana"},
  "termino": {"operador": "gt", "data": "2026-12-01"},
  "modelo": {"codigo": 11, "tipo": "activity", "incluir_subprocessos": false},
  "limite": 25
}
```

Esse é um argumento de `pesquisar_workflows`. Obtenha o código do modelo com `listar_modelos_workflow`; 11 é apenas um exemplo. Para pesquisar outra pessoa, chame `pesquisar_usuarios` com `{"nome":"Maria"}` e passe seus códigos, por exemplo, `"iniciadores":[5]`. Grupos da árvore usam o tipo `processType`; processos usam `activity`.

Filtros `inicio` e `termino` aceitam `eq` (igual), `gt` (após), `gte` (desde), `lt` (antes), `lte` (até) ou `bt` (entre). `bt` exige `data` e `fim`. Datas sem horário usam UTC, reproduzindo a WF022 no log; horário explícito exige fuso. `periodo` substitui a data absoluta: `hoje` com `eq`, ou `inicio_semana` com `gte`. Os períodos são resolvidos pelo servidor. Datas inválidas, períodos invertidos, combinações ambíguas e campos desconhecidos são rejeitados.

Os dois endpoints usam `offset` e `limite` (1–100, padrão 25). A continuação respeita `nextPageOffset` do servidor, inclusive quando ele informa fim da pesquisa. A ordenação da WF022 é `dhStart DESC`, como na tela.

## Dados entregues à IA

| DC010 | Origem / significado |
| --- | --- |
| `identificador`, `titulo` | Identificação do documento |
| `revisao` | `idRevision`, revisão textual do documento |
| `autor`, `autor_revisao` | Nomes obtidos em `extra-fields` |
| `data_documento` | `dtDocument` convertido em ISO 8601 UTC; `data` preserva os milissegundos para compatibilidade |
| `data_criacao` | `null`: o retorno consultado não fornece uma data de criação inequívoca |
| `validade` | `dtValidity`, quando fornecida |
| `situacao`, `situacao_codigo` | Nome e código de situação do documento |
| `categoria`, `possui_arquivos` | Categoria e indicação de arquivo eletrônico |
| `document_ref` | Referência temporária para listar e ler arquivos com a sessão verificada |

O filtro de criação funciona mesmo sem essa data na projeção. `newTimestamp` muda com a consulta e **não é data de criação**. Também não se apresenta `dtDocument` como criação. O filtro `nmAuthor` é o responsável/autor da tela; os nomes devolvidos são explicitamente autor e autor da revisão.

| WF022 | Origem / significado |
| --- | --- |
| `identificador`, `titulo` | `idProcess`, `nmProcess` |
| `inicio`, `termino`, `prazo` | Datas em ISO 8601 UTC; campos ausentes permanecem nulos |
| `situacao_codigo`, `prazo_situacao_codigo` | Códigos da API; não se inventam rótulos para códigos não documentados |
| `iniciador` | Código e nome de quem abriu o workflow |
| `modelo` | Código, identificador e nome do processo/modelo |
| `situacao_revisao` | Identificador e nome da etapa/situação, como “Em solicitação” |
| `tipo`, `avaliacao` | Tipo e resultado de avaliação, quando retornados |
| `quantidade_anexos` | Contagem dos anexos, sem parâmetros de abertura |
| `atividades` | Nome, responsável/executor, data de habilitação e prazo de cada atividade retornada |

O iniciador pode ser diferente do responsável por uma atividade. O campo `revision` da WF022 contém a **situação da revisão**, e não uma versão textual do modelo; o identificador interno `cdRevision` não é apresentado como versão. O SLA detalhado veio nulo nas amostras inspecionadas e ainda não recebe uma projeção própria.

Os detalhes vêm da segunda chamada de consulta, usando o `X-Request-Fingerprint` recebido do servidor na primeira chamada. As linhas são reunidas pelo identificador, não pela posição. O cabeçalho nunca é fabricado, reaproveitado entre pesquisas ou exposto ao modelo. Também não são expostos URLs, comandos, parâmetros cifrados de anexos ou permissões de execução de atividades. Falha de sessão nessa etapa interrompe a resposta. Se o servidor negar somente essa chamada (403), os registros já autorizados pela pesquisa são entregues com `metadados_complementares: false` e `aviso_metadados`; uma negativa na própria pesquisa continua retornando `ACCESS_DENIED`.

Cada workflow entrega até 100 atividades da resposta consultada, com `total_atividades` e `atividades_truncadas`. Isso não representa o histórico completo. Respostas grandes demais pedem redução do limite ou refinamento da pesquisa. `metadados_complementares` indica se todas as linhas receberam a segunda consulta; sem ela, os campos que dependem dessa chamada podem ficar vazios.

## Formulário e anexos do workflow

`ler_formulario_workflow` recebe o identificador (`CM 00123-26`, `IMPACTO 00456-26`) e segue os pedidos da ação "Abrir dados" da WF022, sempre em visualização (`typeScreen=1`): tela do workflow, formulários, tabelas do formulário e grade da aba Anexo. Nenhuma ação de salvar, executar atividade ou enviar arquivo é usada. O mesmo caminho atende CM, avaliação de impacto e processo suporte, porque não depende do modelo. `relacionados` traz os workflows que citam o identificador no título.

`ler_anexo_workflow` recebe o `anexo_ref` dessa resposta, pede ao Suite a cópia temporária de leitura (a mesma do clique no anexo) e extrai o texto. Códigos internos dos anexos não são expostos.

Nos campos de lista, a página traz só o código da opção; o texto vem da mesma consulta que a tela faz (`form_combobox_rpc.php`). `baixar_arquivo` com `anexo_ref` salva o anexo no computador.

O leitor não executa os scripts da página: valores calculados no navegador podem faltar e campos ocultos por regra do formulário podem aparecer. Cada tabela traz a primeira página de registros. Para ajustar o leitor a uma tela diferente, `ruby app.rb --map-workflow` grava as páginas lidas em `logs/mapa-wf022`; elas contêm dados da organização e devem ser apagadas depois.

## Planilhas

As abas são lidas na ordem e com o nome da planilha, células vazias são ignoradas e datas saem como `AAAA-MM-DD`. Acima de 2 milhões de caracteres o texto é cortado com aviso, em vez de falhar. `busca`, em `ler_arquivo` e `ler_anexo_workflow`, devolve só as linhas com o termo, procurando no arquivo inteiro.

## Limites e próxima ampliação

A WF022 oferece contexto útil de acompanhamento, mas esta implementação não lê histórico nem comentários do workflow. Para acrescentá-los, o próximo registro útil é abrir um workflow e consultar essas abas, para identificar os endpoints e suas permissões de leitura. Da mesma forma, a data de criação exata e a versão do modelo exigem uma fonte que devolva esses campos explicitamente.

## Validação

Foram feitas consultas reais com o motor atualizado em 21/12/2026: DC010 com responsável, situações e período de criação; WF022 com modelo e data de término; pesquisa por iniciador/período relativo; pesquisa de pessoas e listagem de modelos. A consulta de criação devolveu documentos com revisão e autores preenchidos; a WF022 devolveu modelos, iniciadores, situações e contagem de anexos. Resultado vazio continua sendo uma resposta válida quando os filtros não encontram registros.

Os testes automatizados usam somente dados fictícios:

```text
ruby tools/query-connector-test.rb
ruby tools/ai-connector-test.rb
node tools/settings-query-test.js
```

As mudanças precisam ser compiladas e o WebViewer e a conexão MCP precisam ser reiniciados para que os clientes instalados carreguem as novas ferramentas. Editar o código não altera o processo já em execução.
