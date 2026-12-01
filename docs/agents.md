# Agentes de IA com o Flutter Designer

O agente produz e o usuário refina. Um agente de IA (Claude Code, Copilot em modo agente, Cursor…)
cria ou altera a UI com **as mesmas operações semânticas e validadas** que o editor visual usa. O
usuário vê tudo acontecer no app rodando e ajusta no painel de propriedades, na árvore, no próprio
app ou no código. Nada aqui tira controle do usuário.

## Como o agente acessa

O motor de código expõe um **servidor MCP** (stdio):

```
dart run designer_code_engine mcp --project <raiz-do-app>
```

* **VS Code 1.101+**: a extensão registra o servidor sozinha (`Flutter Designer (<app>)`); o modo
  agente já enxerga as ferramentas.
* **Claude Code, Cursor e outros**: comando **Flutter Designer: Configure AI Agents (MCP)**. Ele grava
  `.mcp.json` e/ou `.cursor/mcp.json` (e `.vscode/mcp.json` se preferir). Esses arquivos têm caminhos
  absolutos desta máquina: rode o comando de novo depois de atualizar a extensão.
* **Qualquer chat**: **Flutter Designer: Copy Selection for AI Chat** copia o widget selecionado
  (arquivo:linha, propriedades, eventos, código e o alvo das ferramentas) para colar na conversa.

## Ferramentas

| Ferramenta | O que faz |
|---|---|
| `project` | Ponto de partida: o que o designer aprendeu de cada dependência (widgets, como o estado é registrado e lido, o que reconstrói), operações, sessão ao vivo |
| `selection` | O widget que o usuário selecionou no app ("este botão", "aqui"), já descrito |
| `outline` | Árvore de widgets de um arquivo, com o alvo `{line, column}` de cada um |
| `describe_widget` | Propriedades tipadas (valor atual, editor, default, docs), eventos e slots |
| `palette` | Widgets disponíveis (SDK, do projeto, de pacotes) com ids e entradas obrigatórias |
| `components` | Os widgets do próprio projeto: arquivo, tipo (componente, tela…), herança, parâmetros, se roda sozinho |
| `component_host` | Prepara um componente para rodar isolado; diz que valores de design ou dependências faltam |
| `bindings` | Valores em escopo que servem numa propriedade (State, widget, Provider, Bloc, Riverpod…) |
| `event_actions` | Ações de estado para eventos (setState, `context.read`, `bloc.add`, `ref.read`…) |
| `edit` | Aplica uma operação (setProperty, insertWidget, wrapWidget, bindProperty, setEventAction, `addPreview` para gerar `@Preview` oficiais…) |
| `select_widget` | Seleciona um widget no app e no VS Code, para mostrar ao usuário do que se trata |
| `screenshot` | PNG renderizado pelo app (tela inteira ou um widget) |
| `hot_reload` | Recarrega o app (o `edit` já recarrega sozinho) |
| `attach` | Usa um app iniciado pelo próprio agente (`flutter run`), pela URI do VM service |

## Garantias do `edit`

* Valida com o analyzer: se a edição criaria um erro novo, ela é recusada e **nada é gravado**. A
  resposta traz os diagnósticos.
* É mínima e preserva o código: só o trecho necessário muda. Imports, `const` e formatação ficam por
  conta do motor.
* `dryRun: true` devolve o diff sem gravar.
* Arquivo com alterações **não salvas** no editor nunca é sobrescrito. O agente recebe um pedido para
  o usuário salvar antes.
* Arquivos fora do projeto são recusados.
* Quando há app rodando, o `edit` faz hot reload e informa `reloaded: true`.

## Sessão ao vivo

Durante uma sessão de design, a extensão publica `.dart_tool/flutter_designer/session.json`: URI do VM
service, modo, seleção do usuário e arquivos sujos. A pasta `.dart_tool` é ignorada pelo git em
projetos Flutter, e o arquivo é marcado inativo quando a sessão termina. Para desligar a publicação:
`flutterDesigner.agents.shareSession: false`.

## Fluxo recomendado para o agente

1. `project` → `selection` (o foco do usuário) → `outline`/`describe_widget`.
2. `edit` com `dryRun` quando houver dúvida; depois `edit` de verdade.
3. `screenshot` para conferir; `select_widget` para mostrar ao usuário.
4. Pedir ao usuário que refine no visual (cores, espaçamentos, textos) em vez de adivinhar.

## Código que o designer edita melhor

Valem para qualquer autor, humano ou agente:

* UI construída com chamadas de construtor dentro de `build` (ou de métodos auxiliares), não montada
  por reflexão ou mapas.
* Telas e componentes reutilizáveis como classes `StatelessWidget`/`StatefulWidget` públicas: aparecem
  na paleta.
* `@Preview` (de `package:flutter/widget_previews.dart`) em funções que criam um componente com dados
  de exemplo: viram o preview da paleta.
* Estado em campos de `State`, `ChangeNotifier`, Cubit/Bloc ou providers do Riverpod: viram
  binding e ações sem configuração.
* Valores calculados podem continuar expressões (aparecem como `fx` ou 🔗 e não são sobrescritos sem
  intenção explícita).
