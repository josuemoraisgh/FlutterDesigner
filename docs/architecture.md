# Arquitetura do Flutter Designer

## 1. Visão geral

Três processos cooperam; cada um tem uma responsabilidade única:

```
┌──────────────────────── VS Code ────────────────────────┐
│ vscode_extension                                        │
│  vscode/ (adaptadores, views, comandos)                 │
│     │                                                   │
│  core/ DesignSession ─── orquestra o ciclo fechado      │
│     │            │             │              │         │
│ RuntimeClient  CodeEngine   DocumentStore  ReloadCoord. │
└─────┼────────────┼─────────────────────────────┼────────┘
      │ VM Service │ JSON-RPC (stdio)            │ DAP hotReload /
      │ (WebSocket)│                             │ reloadSources
┌─────▼──────────┐ ┌▼───────────────────────┐ ┌──▼──────────────┐
│ App Flutter     │ │ designer_code_engine   │ │ flutter_tools   │
│ (debug)         │ │ analyzer + dart_style  │ │ (Dart-Code/DAP) │
│ DesignerBinding │ │ + analyzer_plugin      │ └─────────────────┘
│ runtime         │ └────────────────────────┘
└─────────────────┘
```

* **Runtime** (`flutter_designer_runtime`): sabe tudo sobre a árvore *viva* (Elements, RenderObjects,
  geometria, ponteiro). Não conhece código-fonte além da `CreationLocation`. Nunca edita código: ele
  *pede* (drop, move, ações de teclado).
* **Code engine** (`designer_code_engine`): sabe tudo sobre o *código* (AST resolvida, tipos,
  parâmetros, imports, formatação). Não conhece o runtime. Calcula edições mas **não escreve arquivos**.
* **Extensão** (`vscode_extension`): costura os dois mundos e é dona dos documentos (buffers do VS Code),
  do histórico de undo e do hot reload.

## 2. Módulos e SOLID

| Princípio | Onde aparece |
|---|---|
| **S**ingle responsibility | `DesignTree` (estrutura), `DesignHitTester` (geometria), `DropTargetResolver` (alvos), `DesignOverlayPainter` (pintura), `DesignerController` (regras de interação), `DesignerServiceExtensions` (protocolo). No engine: `NodeLocator`, `ParentLink`, `WidgetDescriber`, `SourceLayout`, `EditValidator`, `ConstRepair`, `FormattingPolicy`, `EditTransactionRunner`. |
| **O**pen/closed | Novas operações = nova classe `EditOperation` registrada por nome. Novos tipos de propriedade = novo `ValueCodec`. Novos layouts de drop = nova `ContainerLayoutStrategy`. Novas fontes de widgets = novo `WidgetProvider`. Novos rótulos na árvore = novo `NodeLabeler`. Editores do webview = tabela `editors`. |
| **L**iskov | `FileDocumentStore` e `VsCodeDocumentStore`; `VmServiceHotReloader` e `DapHotReloader`; `ScriptedInteraction` e `VsCodeInteraction` são intercambiáveis (o E2E usa os primeiros, a extensão os segundos, com o mesmo `DesignSession`). |
| **I**nterface segregation | `CodeEngine` (operações) separado de `CodeEngineProcess` (encanamento); `NameQualifier`, `SourceLocator`, `PointerPassthroughPolicy`, `DesignerEventSink`, `ServiceExtensionRegistrar` são interfaces pequenas por consumidor. |
| **D**ependency inversion | `DesignSession` depende de `RuntimeClient`, `CodeEngine`, `DocumentStore`, `ReloadCoordinator`, `UserInteraction`. O controller do runtime depende de `DesignerEventSink`. O engine depende de `AnalysisWorkspace`. As implementações concretas só são escolhidas nos *composition roots*: `DesignerBinding`, `DesignerCodeEngine.open`, `extension.ts`. |

## 3. Fluxo de seleção

1. Usuário clica no app em DESIGN. `RenderDesignInput` (camada sobre o app, opaca só em DESIGN) recebe o
   evento — o app não recebe nada, então `onPressed`/navegação não disparam.
2. `DesignHitTester` faz o hit-test geométrico (mesma semântica do Inspector: offstage, paint clip,
   menor área primeiro) e mapeia o RenderObject para o `Element` criador (`debugCreator`).
3. `DesignTree.designNodeAtOrAbove` sobe até o primeiro Element cujo widget foi criado num arquivo do
   projeto (`CreationLocation.of(widget)` + `ProjectScope`).
4. O runtime publica `flutter_designer.selectionChanged` com id, tipo, `location {file,line,column}`,
   `occurrence`, tamanho, ancestrais.
5. `DesignSession` lê o documento (incluindo alterações não salvas) e chama
   `engine.describeWidget(path, content, {line, column})`.
6. O engine resolve o arquivo, acha o `InstanceCreationExpression` cuja `constructorName` começa na
   coluna informada e descreve parâmetros (tipo, editor, valor atual decodificado, default, doc),
   slots (`child`, `children` com `if`/`for`/spread) e eventos.
7. Views (Widget Tree, Properties) observam `onDidChangeSelection`.

## 4. Fluxo de edição (transação)

```
UI → DesignSession.applyEdit (fila serial)
   → engine.edit(path, conteúdoAtual, operação, params)
       resolve (overlay em memória) → plan (EditOperation) → aplica em memória
       → valida (erros novos do analyzer?) ─ não ─► reparo de const → revalida
       → formata (só se o arquivo já estava formatado) → mapeia âncora
       ◄─ {status: ok|needsDecision|refused|rejected|noChange, newContent, anchor}
   → needsDecision: pergunta ao usuário (QuickPick) e repete com `strategy`
   → refused requiresInput: pede expressões Dart e repete com `arguments`
   → ok: DocumentStore.replace (só o trecho mínimo, via WorkspaceEdit) → save
        → histórico (com coalescência por propriedade)
        → ReloadCoordinator.afterSave (espera reload-on-save do Dart-Code; senão dispara)
           └ falhou? rollback automático do texto + reload
        → runtime.select(âncora) → seleção sobrevive ao reload
```

Rollback é por construção: o engine nunca escreve em disco; um candidato rejeitado simplesmente não é
aplicado. Se o hot reload falhar depois de aplicado, o texto anterior é restaurado.

## 5. Source mapping

Ver [ADR 0002](adr/0002-source-mapping-via-creation-location.md). A âncora é a posição do **nome do
construtor** (o que `CreationLocation` reporta; confirmado empiricamente por teste). Depois de editar, o
engine devolve a nova linha/coluna do nó afetado, mapeando a posição pelas edições (`TextEdits.mapOffset`)
e pela formatação (`mapThroughFormatting`, que conta caracteres significativos — imune a reindentação e a
vírgulas finais).

## 6. Árvore runtime × árvore fonte

* A **Widget Tree** mostra a árvore *runtime* (o que está na tela), filtrada para widgets do projeto.
* `occurrence` distingue instâncias geradas pela mesma expressão (loops, builders, helpers).
* O engine classifica cada nó como `static`, `conditional` (`if`, `?:`) ou `generated` (`for`, spread,
  builders, `.map`) via `ParentLink`. Nós gerados editam o *template* (todas as instâncias) e operações
  estruturais que quebrariam `if`/`for` são recusadas com mensagem.
* `describeWidget` lista as entradas de `children` como `widget | if | for | spread | expression` para a UI
  mostrar os construtos sem achatá-los.

## 7. Widget Registry

`WidgetRegistry` compõe `WidgetProvider`s:

* `SdkCatalogProvider` — catálogo curado como **dados** (templates com placeholders `@{Classe|biblioteca}`);
  todo template é inserido e validado contra o SDK instalado no teste `edit_test.dart`.
* `ProjectWidgetProvider` — autodescoberta via element model (classes públicas, concretas, que estendem
  `Widget`, com construtor público). Parâmetros obrigatórios recebem *defaults de design* seguros
  (`'Nome'` para `nome`, `0`, `false`, primeiro valor de enum, `Placeholder()`, closures vazias); os que não
  têm default seguro viram `requiredInputs` — a inserção é recusada até o usuário fornecer expressões
  (nunca gera código inválido silenciosamente).
* `PackageWidgetProvider` — metadados declarativos `flutter_designer.yaml` no pacote (pacotes "designer
  aware") + autodescoberta sob demanda da biblioteca pública do pacote.
* Overrides do projeto: `flutter_designer.yaml` na raiz do projeto.

Imports: `FileNameQualifier` reaproveita nomes já em escopo, adiciona import pelo `ChangeBuilder` do
`analyzer_plugin` (o mesmo usado pelos assists do Analysis Server) e usa prefixo em conflito. Famílias
(`flutter:material`) resolvem para `package:material_ui/material_ui.dart` ou `package:flutter/material.dart`
conforme o arquivo/projeto (Flutter 3.47+ separou Material/Cupertino em pacotes).

## 8. Edições AST — preservação do código humano

* Cada operação produz **edições mínimas posicionadas pela AST** (offsets de nós/tokens): trocar um
  argumento substitui só a expressão; `wrap` insere texto antes/depois do nó sem tocar nele; `move` copia o
  texto original (comentários, callbacks e expressões intactos).
* Expressões não literais aparecem como `fx`; sobrescrevê-las exige intenção explícita
  (`overwriteExpression`).
* `const`: valores const-capazes recebem `const` só fora de contexto const; quando uma edição invalida um
  contexto const, `ConstRepair` remove o `const` responsável e o recoloca nos filhos que ainda podem ser
  const — como um desenvolvedor faria.
* Formatação: `dart format` no arquivo inteiro **apenas** se ele já estava formatado (então o único diff é
  o nosso); caso contrário, só o texto inserido é moldado por `SourceLayout` (vírgulas, indentação,
  quebras), e o resto do arquivo fica byte-idêntico.

## 8.1 Editores especializados e valores compostos (fase 2)

* **Valores compostos** (`TextStyle`, `BoxDecoration`, `InputDecoration`, `BorderSide`, bordas…) são
  editados como grupos aninhados. `ArgumentHost` abstrai "algo com argumentos editáveis" — uma chamada de
  construtor *ou* uma chamada `copyWith` — e `PropertyEditPlanner` percorre o `path`, criando o objeto
  quando ausente (tipos abstratos mapeiam para o concreto idiomático: `Decoration` → `BoxDecoration`) ou
  usando `?.copyWith(...)` sobre expressões de tema. A lista de tipos é dado (`CompositeTypes`).
* Codecs novos: `BorderRadius` (usa `BorderRadius.circular` fora de contexto const e
  `BorderRadius.all(Radius.circular)` dentro), `BoxConstraints`. `Alignment` usa o `PresetCodec` com grade
  3×3 no webview.
* **Ícones**: o engine avalia as constantes de `Icons`/`CupertinoIcons` (code points); o webview carrega a
  fonte real (`materialicons-regular.otf` do SDK) via `FontFace` e mostra os glifos.
* **Assets**: parâmetros de asset (`Image.asset`, `AssetImage`…) usam seletor com miniaturas; view
  "Assets" lista o `pubspec` e insere `Image.asset(...)` no widget selecionado.
* **Eventos**: `createEventHandler` gera método com a assinatura exata do callback (nome a partir do rótulo
  do botão, ex.: `_onSalvarPressed`) ou **extrai a closure existente** preservando corpo e nomes de
  parâmetros; "Ir para" abre a declaração do método.
* **Stack**: soltar dentro de `Stack` envolve em `Positioned(left, top)` no ponto do clique; arrastar um
  filho de `Stack` atualiza `left/top` (uma transação `setProperties`) ou o envolve em `Positioned`.
  Fora de `Stack`, arrastar continua significando reordenar — Flutter não vira posicionamento absoluto.
* **Preview da paleta**: o engine gera `.dart_tool/flutter_designer/palette_previews.dart` (uma *factory*
  por template, imports com prefixo por biblioteca — sem conflitos), valida com o analyzer num caminho
  virtual e descarta entradas que não compilariam; o entrypoint passa o mapa ao runtime, que monta o
  widget num host fora da tela com `InheritedTheme.captureAll` + `Localizations.override` (tema e
  localização do app) e captura via `RepaintBoundary.toImage`. O tooltip da paleta mostra a imagem
  (`resolveTreeItem`, cache por sessão).
* **Copiar/colar**: `copyWidget` devolve o texto do nó e os imports de que ele depende (elementos
  resolvidos na AST → diretivas de import do arquivo, inclusive prefixadas); colar insere como irmão
  quando a seleção está numa lista (senão no slot padrão) e adiciona os imports no destino.
* **Extract Widget**: reutiliza o refactoring oficial do Analysis Server (code action do Dart-Code).
* **Preview real**: o runtime pinta o widget selecionado (`OffsetLayer.toImage` do repaint boundary do
  app — o app tem seu próprio `RepaintBoundary`, então o overlay não aparece) e o painel mostra a imagem.

## 8.2 Fase 3

* **Viewport/responsividade**: `ViewportFrame` sobrescreve o `MediaQuery` entre a `View` e o app (tamanho
  lógico, DPR, escala de texto, `platformBrightness`) e encaixa o app com `FittedBox`. O app fica sob uma
  `GlobalKey`, então trocar de viewport faz *reparenting* sem perder estado; layouts responsivos,
  `LayoutBuilder` e `ThemeMode.system` reagem ao vivo. Coordenadas de `Stack` usam `globalToLocal`
  (corretas sob a escala).
* **Multi-seleção**: Shift+clique (app) ou multi-seleção na árvore; o painel mostra só as propriedades
  comuns (mesmo nome e tipo) e `setPropertyMany` aplica a todos numa transação por arquivo (um undo).
* **Ações de evento** (§31/§33): Navigate (`Navigator.push(MaterialPageRoute(...))` para um widget do
  projeto), SnackBar, Dialog e Pop, gerados como Dart comum, com a aridade do callback respeitada; se o
  evento já tem código, a substituição exige confirmação.
* **`@Preview` oficial**: funções anotadas com `package:flutter/widget_previews.dart` viram o grupo
  "Previews" da paleta, com preview real (galeria de componentes, §76).
* **Inspetor de tema**: o arquivo gerado expõe `designerThemeSnapshot(context)` (o runtime continua sem
  depender de Material); o painel "Flutter Theme" mostra ColorScheme, TextTheme, M2/M3 e brilho, ao vivo.
* Catálogo: flags `const` erradas (mascaradas pelo reparo de const) foram corrigidas e o teste agora
  exige que nenhum template precise de reparo.
* **Converter widget** (§54/§63): tabela de conversões (dados) — `Row ↔ Column`, estático ↔ implicitamente
  animado (`Container ↔ AnimatedContainer`, `Opacity`, `Padding`, `Align`, `Positioned`,
  `DefaultTextStyle`; adiciona/remove `duration`/`curve`/`onEnd`) e tipos de botão. Só o nome do
  construtor e os argumentos necessários mudam; o resto do texto fica intacto.
* **Rotas** (§33): descoberta sintática de `MaterialApp/CupertinoApp/WidgetsApp(routes: {...})` e
  `GoRoute(path:, name:)`; ações `navigateNamed` (`pushNamed`) e `goRoute` (`context.go`, importa
  go_router — rejeitado com segurança se o pacote não existir).
* **Design-time data** (§35): `designTimeData` no `flutter_designer.yaml` fornece expressões para
  parâmetros obrigatórios — habilita o preview real e pré-preenche o prompt de inserção (nunca insere
  sozinho). Nomes de tipo nas expressões são qualificados para a biblioteca do widget.

## 8.3 Modo básico (apps sem o runtime do designer)

Ver [ADR 0009](adr/0009-basic-mode-flutter-inspector.md). A `DesignSession` depende da interface
`DesignerRuntime`; o `InspectorRuntime` a implementa só com `ext.flutter.inspector.*` (modo de seleção
nativo, eventos `navigate`, árvore resumida, `setSelectionById`, `screenshot`). Um F5 comum conecta
sozinho em modo básico: selecionar, editar propriedades/eventos, hot reload, undo e preview funcionam;
os recursos que dependem do runtime são escondidos ou recusados com uma mensagem clara.

## 8.4 Data binding e state management

Ver [ADR 0010](adr/0010-data-binding-and-state-management.md). Cada propriedade pode ser literal (editor
especializado), expressão (`fx`) ou *binding* (🔗).

O `BindingService` monta o `BindingScope` da posição: locais, variáveis de builder/loop, campos do
`State`, `widget.*` e top-level. Nenhuma tecnologia está codificada
([ADR 0012](adr/0012-dependency-inference.md)). O resto é **deduzido das dependências pela forma das
APIs**:
* `ProvidedTypes`: o que o app registra (`Provider<T>`, `registerSingleton<T>`, `c.add(Repo.new)`…);
* `StateApis`: buscas `T m<T>()`, buscas por chave (`ref.watch(p)`), widgets observadores;
* `Reactivity`: o que reconstrói a tela (observador do pacote, ou `ListenableBuilder`/`StreamBuilder`/
  `FutureBuilder`);
* `ContextAccessorIndex`: `X.of(context)` e extensões de `BuildContext`.

O `InferredState` combina essas peças em fontes de binding e em ações. Membros de qualquer tipo são
expandidos só por caminhos que levam ao tipo de destino.

As ações de evento saem das mesmas peças: `setState(() => x++)`, `context.read<Cart>().add(…)`,
`bloc.add(Evento())`, `ref.read(p.notifier).m()`, `inject<Repo>().m()`, `Get.find<C>().m()`,
`contagem.value++`, `widget.onSalvar?.call()`, `Navigator.of(context).pop()`. Receitas em
`flutter_designer.yaml` só corrigem ou acrescentam (`RecipeAdapter`). Tudo é Dart comum, validado pela
transação.

O `DependencyService` da extensão mantém o designer alinhado ao `pubspec`: roda `pub get` quando falta,
o motor recria o contexto do analyzer e reanalisa, e a view "Dependencies" mostra o perfil de cada
pacote.

## 8.5 Agentes de IA (MCP)

Ver [ADR 0011](adr/0011-ai-agents-via-mcp.md) e o [guia](agents.md). O motor expõe um servidor MCP
(`designer_code_engine mcp`) com ferramentas `McpTool` sobre o mesmo facade usado pela extensão:
`outline`, `describe_widget`, `palette`, `bindings`, `event_actions`, `edit` (validado; nunca grava se
houver erro novo, nem por cima de um arquivo sujo no editor).

A extensão publica a sessão ao vivo em `.dart_tool/flutter_designer/session.json` (`SessionBridge`),
e o MCP a usa pelo VM service para `selection`, `select_widget`, `screenshot` e `hot_reload`. O
agente produz e o usuário refina no visual.

## 8.6 Component Designer (componente isolado)

Ver [ADR 0014](adr/0014-component-designer.md). O motor mantém um índice de componentes
(`ComponentIndex`: arquivo, linha, tipo, herança, parâmetros, se roda sozinho) a partir do registry
incremental, e gera o host da Component Session (`ComponentHostGenerator`) com três peças:
* ambientes (`HostEnvironment`);
* valores de design (`PreviewValues`, uma cadeia de `PreviewValueProvider`);
* cenários (yaml e `@Preview`).

O host é validado pelo analyzer antes de ser escrito. O runtime marca a sessão (`session.kind =
component`), troca a caixa vermelha por `ComponentErrorView` e publica `componentError`. Na extensão,
CodeLens, busca e launcher usam a mesma `DesignSession` do app.

## 8.7 Ferramentas oficiais por composição

Ver [ADR 0013](adr/0013-official-tools-by-composition.md) e o
[plano](plans/official-tools-integration.md).
* **Páginas do DevTools embutidas.** `DevToolsServer` (core) sobe o `dart devtools --machine` do SDK
  do usuário sob demanda e reaproveita o DTD do Dart-Code. `DevToolsPageView` mostra o Inspector e o
  Sidebar no container do designer.
* **Seleção designer ↔ Inspector.** Fica no runtime (`InspectorSelectionSync`), pela API pública do
  framework.
* **`@Preview` oficiais.** São gerados pela operação `addPreview`, com os valores de design da
  Component Session.
* **Sem app.** Um terceiro `DesignerRuntime`, o `SourceRuntime`, faz a mesma `DesignSession` (painel
  de propriedades, árvore, undo) funcionar sobre o código, seguindo o cursor.

## 9. Runtime bridge, segurança e release

* Protocolo sobre o VM Service ([ADR 0004](adr/0004-protocol-over-vm-service.md)): nenhuma porta nova;
  herda bind em loopback e o código secreto da URI do VM Service.
* Release ([ADR 0001](adr/0001-runtime-binding-and-debug-only-entrypoint.md)): o runtime é `dev_dependency`
  e só é importado por `.dart_tool/flutter_designer/designer_main.dart`; builds release compilam
  `lib/main.dart` e não podem conter código do designer. Defesa extra: `kDebugMode` (constante) em
  `ensureInitialized` e no registro das extensions.
* Lease: em DESIGN, se a IDE parar de enviar `ping` (45 s), o app volta sozinho para RUN.
* Hot restart: novo isolate → `RuntimeClient` detecta `ServiceExtensionAdded` → nova handshake → modo e
  seleção restaurados.

## 10. Hot reload

`ReloadCoordinator.afterSave`: o Dart-Code faz hot reload ao salvar (padrão `manual`), então primeiro
esperamos o evento `reassembled` do runtime por até `flutterDesigner.reloadWaitMs`; só se ninguém
recarregou disparamos nós (DAP `hotReload` na sessão do VS Code, ou o serviço `reloadSources` registrado
pelo `flutter_tools` no VM Service). Resultado: exatamente um reload por edição (observado no teste no VS
Code: "Reloaded 1 of 1069 libraries in 623ms").

## 11. Desempenho

* Hit-test de hover coalescido (um por volta do event loop); overlay é *repaint boundary* (repintar
  seleção não repinta o app).
* Detecção de mudança de árvore por *fingerprint* estrutural com throttle de 400 ms, apenas com IDE
  conectada; checagem de membro do projeto memoizada por arquivo.
* Engine: daemon de longa duração (analyzer aquecido), requisições serializadas; só o arquivo alvo é
  re-resolvido por edição. Slider/números: debounce no webview + coalescência no histórico.

## 12. Extensibilidade (plugins)

Pontos de extensão já existentes: `WidgetProvider`, `flutter_designer.yaml`, `ValueCodec`,
`EditOperation`, `EventActionBuilder`, `BindingSourceProvider`/`EventActionProvider` (dedução e
receitas), `McpTool`, `ContainerLayoutStrategy`, `NodeLabeler`, `DesignerKeymap`, editores
do webview.
Planejado: carregar codecs/operações/editores de pacotes "designer aware" (ver roadmap).

## 13. Limitações atuais

Ver o [registro de limitações](limitations.md): lista única, com IDs estáveis (L-NNN) e status de cada
item (aberta, parcial, resolvida com commit, ou por decisão).

## 14. Roadmap

* **Fase 2 (feito)**: valores compostos aninhados + `copyWith`, BorderRadius, BoxConstraints, Alignment 3×3,
  navegador de ícones com glifos, seletor/view de assets, criar/extrair/ir para handler, `Positioned` em
  Stack (drop e arraste), preview real do widget selecionado.
* **Fase 2 (concluída)**: preview real dos itens da paleta, copiar/recortar/colar com imports, Extract
  Widget (refactoring do Analysis Server), fonte de CupertinoIcons, engine AOT empacotado no VSIX
  (`npm run package`).
* **Fase 3 (feito)**: viewport/DPR/escala de texto/brilho ao vivo, multi-seleção, ações de evento
  (navegação por widget/rota nomeada/go_router, SnackBar, diálogo, pop), galeria `@Preview`, inspetor de
  tema, converter widget (Row↔Column, animado, botões), design-time data.
* **Fase 3 (restante)**: forçar M2/M3 e temas alternativos ao vivo (exige injeção abaixo do
  `MaterialApp`), estados de widget (WidgetState), editor de animações explícitas, plugins com
  codecs/operações próprios. (Feitos: modo básico via Inspector; data binding e adaptadores de state
  management.)
