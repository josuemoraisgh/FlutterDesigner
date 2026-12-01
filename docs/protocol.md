# Protocolos

## 1. IDE ↔ runtime (v1.0.0)

Transporte: **VM Service** do app em debug (o mesmo usado por DevTools/Inspector).

* IDE → runtime: service extensions `ext.flutter_designer.<método>`, parâmetros `Map<String,String>`
  (listas/objetos em JSON), sempre com `isolateId`.
* runtime → IDE: `developer.postEvent('flutter_designer.<evento>', dados)` no stream `Extension`.
* Erros: `ServiceExtensionResponse.error` com `{code, message}` em `error.data.details`.

Fontes: `packages/flutter_designer_runtime/lib/src/protocol.dart` e
`packages/vscode_extension/src/core/runtime/protocol.ts` (um teste garante que estão sincronizados).

### Handshake e versionamento

`handshake {protocolVersion, clientName, projectRoots: JSON}` →
`{protocolVersion, runtimeVersion, flutterVersion, dartVersion, platform, capabilities[], projectRoots, mode, selection, session}`.
`session = {kind: application|component, component?, context?: isolated|application}`: uma
*Component Session* hospeda um único componente (gerado por `componentHost`) em vez do app; com
`context: application`, o `main()` do app rodou e o componente é uma página sobre o Navigator dele
(a árvore de design fica focada nessa página).
Majors diferentes → erro `incompatibleProtocol` (a IDE mostra mensagem clara). Capabilities permitem
feature-detection por versões futuras.

### Métodos

| Método | Parâmetros | Resultado |
|---|---|---|
| `handshake` | ver acima | ver acima |
| `ping` | — | `{mode}` (renova o lease de DESIGN) |
| `setProjectRoots` | `roots` (JSON) | `{projectRoots}` |
| `setMode` | `mode: run\|design` | estado |
| `getState` | — | `{mode, selection, placement, viewport, session}` |
| `getTree` | — | `{fingerprint, nodeCount, roots: TreeNode[]}` |
| `getNode` | `id` ou `file,line,column[,occurrence]` | `NodeDetails` |
| `select` | idem + `additive?` (multi-seleção) | `{node}` |
| `selectRelative` | `direction: parent\|firstChild\|nextSibling\|previousSibling` | `{node}` |
| `clearSelection` | — | `{node:null}` |
| `highlight` | alvo ou nada | `{highlighted}` |
| `beginPlacement` | `token, label` | estado |
| `cancelPlacement` | — | estado |
| `simulatePointer` | `kind: tap\|hover\|drag, x, y[, toX, toY]` | estado (automação/E2E) |
| `screenshot` | alvo, `maxSize?` | `{png (base64), width, height, logicalSize}` — o widget como o Flutter o pintou, sem o overlay |
| `renderPreview` | `id` (definição da paleta), `maxSize?` | `{png\|null, …}` — renderização real, fora da tela, com tema/localização do app |
| `setViewport` | `width?, height?, devicePixelRatio?, textScale?, brightness?: light\|dark` (vazio = janela real) | estado (com `viewport`) |
| `getTheme` | — | `{theme: {useMaterial3, brightness, colorScheme{role: argb}, textTheme{role: {size, weight, family, height}}}\|null}` |
| `setInspectorSync` | `announce: true\|false` | `{announce}` — anunciar a seleção do designer ao Flutter Inspector (`developer.inspect`); a IDE liga só enquanto mostra o Inspector, porque depuradores imprimem cada anúncio. O espelhamento silencioso (`InspectorSelection.currentElement`) e o sentido Inspector → designer ficam sempre ativos. Capability `inspectorSync`. |

`TreeNode = {id, type, location:{file,line,column}, occurrence, label?, children}`.
`NodeDetails` acrescenta `instances, widget, renderObject, size, constraints, rect, ancestors, childCount`.

### Eventos

| Evento | Dados |
|---|---|
| `ready` | versões |
| `modeChanged` | `{mode, reason}` (`ide`, `leaseExpired`) |
| `selectionChanged` | `{reason: pointer\|keyboard\|ide\|reload\|inspector, node, additional: NodeRef[]}` (`inspector`: selecionado no Flutter Inspector; a seleção do designer também vira a do Inspector) |
| `treeChanged` | `{fingerprint}` |
| `dropRequested` | `{token, label, target: DropTargetRef}` |
| `moveRequested` | `{node: NodeRef, target: DropTargetRef, withinStack?}` |
| `actionRequested` | `{action: delete\|duplicate\|undo\|redo\|openSource\|primaryEdit\|moveUp\|moveDown\|toggleMode\|copy\|cut\|paste, node}` |
| `reassembled` | `{selection}` (após hot reload) |
| `componentError` | `{component, message, library?, stack?}` (só em Component Session: o componente lançou; até 40 linhas de stack) |

`DropTargetRef = {kind: list|into, parent, before, after, axis, position?}` — expresso em nós *runtime*; o
engine mapeia cada vizinho para o elemento da lista que o contém, preservando `if`/`for`/spread.
`position` (relativa ao pai) só existe em containers com ordem-z (`Stack`): é onde o `Positioned` vai.
Num arraste dentro do mesmo Stack, `node` é o filho direto do Stack que contém o que foi agarrado e
`position` é o novo canto superior esquerdo.

### Modo básico (sem o runtime do designer)

Quando o app não tem o runtime ([ADR 0009](adr/0009-basic-mode-flutter-inspector.md)), a extensão usa só
as extensões do Flutter Inspector, presentes em todo app em debug:

| Uso no designer | Extensão / stream |
|---|---|
| raízes do projeto (para `createdByLocalProject`) | `ext.flutter.inspector.addPubRootDirectories` |
| modo DESIGN/RUN | `ext.flutter.inspector.show {enabled}` |
| seleção feita no app | evento `navigate` no stream `ToolEvent` (`fileUri`, `line`, `column`) |
| árvore | `ext.flutter.inspector.getRootWidgetTree` (resumida, com `creationLocation`) + `disposeGroup` |
| selecionar a partir da IDE | `ext.flutter.inspector.setSelectionById` |
| tamanho do nó | `ext.flutter.inspector.getLayoutExplorerNode` |
| preview | `ext.flutter.inspector.screenshot` |
| fim do reload | retorno de `reloadSources` (não há evento `reassembled`) |

Capacidades declaradas: `selection`, `tree`, `screenshot`. Os outros métodos falham com
`RuntimeError('unsupported')`.

## 2. IDE ↔ code engine (v1.0.0)

JSON-RPC 2.0 com framing `Content-Length` (estilo LSP) em stdin/stdout; logs em stderr. Requisições
processadas em ordem. Erros: `error.data = {code, message, data?}`.

| Método | Parâmetros | Resultado |
|---|---|---|
| `initialize` | `projectRoot, sdkPath?` | `{engineVersion, protocolVersion, operations[]}` |
| `describeWidget` | `file, content?, target:{line,column}\|{offset}` | `WidgetDescription` |
| `outline` | `file, content?` | árvore fonte por declaração |
| `edit` | `file, content?, operation, params` | `EditResult` |
| `palette` | — | `{widgets[], packages[]}` |
| `discoverPackage` | `package` | definições |
| `wrappers` | — | definições com template de wrap |
| `icons` | `className: Icons\|CupertinoIcons` | `[{name, codePoint, fontFamily, fontPackage}]` (avaliação de constantes) |
| `copyWidget` | `file, content?, target` | `{source, imports: [{uri, prefix?}], className}` |
| `generatePreviews` | — | `{path, count, ids, dropped, problems}` (gera e valida `palette_previews.dart`) |
| `routes` | — | `{routes: [{kind: named\|goRouter, path, name?, file, line}], usesGoRouter}` |
| `bindings` | `file, content?, target, name, path?` | `{type, candidates: [{id, expression, label, group, type, reactive, conversion?, note?, wrapsWith?}]}` |
| `packages` | — | `{packages: [{name, version, direct, widgetCount, widgets, state: {lookups, keys, wrappers, registered}, accessors, recipes}]}` — o que foi deduzido de cada dependência |
| `eventActions` | `file, content?, target` | `{adapters, actions: [{id, label, group, code, arguments: [{name, type}]}]}` |
| `projectInfo` | — | pubspec, assets, fontes, dependências |
| `generateEntrypoint` | `target?` | `{path, relativePath, runtimeDependencyPresent}` |
| `componentHost` | `file, name, environment?: auto\|material\|cupertino\|minimal\|app, scenario?, arguments?: {param: expr}, constructor?, target?` (entrypoint do `app`, padrão `lib/main.dart`) | `{ok, reason?: missingArguments\|invalidHost, component, kind, environment, environments, environmentReason, context: isolated\|application, page, scenario, scenarios[], requirements[{type, via, package}], arguments{param: {value, source: generated\|designTimeData}}, missing[], problems[], path, relativePath, runtimeDependencyPresent, content?, previews?}` — gera e valida `.dart_tool/flutter_designer/component_main.dart` (nada é escrito se `ok` for falso) |
| `components` | `query?, file?` | `{components: [{id, name, kind, package, category, file, line, supertypes, parameters[{name, type, required, named, default?}], required[], previewable, missing?, scenarios}]}` — índice de componentes do projeto e pacotes locais |
| `filesChanged` | `files[]` | — |
| `shutdown` | — | — |

`content` é o buffer atual do editor (com alterações não salvas); o engine usa overlay em memória.

### Operações de `edit`

| Operação | Parâmetros |
|---|---|
| `setProperty` | `target, name, value, path?, overwriteExpression?` |
| `setProperties` | `target, values: [{name, path?, value}], overwriteExpression?` (uma transação) |
| `removeProperty` | `target, name, path?` |
| `setPropertyMany` | `targets: [{line,column}], name, path?, value` (multi-seleção, uma transação) |
| `setEventAction` | `target, name, action: {kind: navigate\|navigateNamed\|goRoute\|snackbar\|dialog\|pop\|state, widget?, route?, message?, title?, id?, arguments?}, strategy?` (`state`: `id` de `eventActions`, `arguments` como expressões Dart) |
| `bindProperty` | `target, name, path?, candidate` (`id` de `bindings`; ValueNotifier envolve com `ValueListenableBuilder`) |
| `convertWidget` | `target, to` (`describeWidget.node.conversions` lista os destinos) |
| `createEventHandler` | `target, name, methodName?` (cria método tipado ou extrai a closure existente) |
| `insertWidget` | `parent, slot?, before?, after?, index?, widget:{definitionId}\|{source}, arguments?, strategy?, positioned?:{left,top}, imports?:[{uri,prefix?}]` |
| `deleteWidget` | `target` |
| `moveWidget` | `target, parent, slot?, before?, after?, index?, strategy?` |
| `moveSibling` | `target, direction: up\|down` |
| `duplicateWidget` | `target` |
| `wrapWidget` | `target, wrapper` (id) ou `target, template` (`@{Classe}(…, child: $child)`) |
| `unwrapWidget` | `target` |
| `addPreview` | `className, variations?: [light, dark, largeText, phone, tablet] (padrão light+dark), arguments?: {param: expr}, functionName?` — escreve uma função `@Preview` oficial (uma anotação por variação) com os valores de design da Component Session |

Valores (`value`): `{kind:'literal', value}`, `{kind:'enum', value}`, `{kind:'preset', value, className?}`,
`{kind:'color', argb}`, `{kind:'colorRef', className, member}`, `{kind:'edgeInsets', mode, left, top, right, bottom}`,
`{kind:'borderRadius', mode, topLeft, topRight, bottomLeft, bottomRight}`,
`{kind:'boxConstraints', minWidth, maxWidth, minHeight, maxHeight}` (max nulo = infinito),
`{kind:'duration', milliseconds}`, `{kind:'expression', source}`, `{kind:'null'}`.

`path` percorre valores compostos: `{path: ['style'], name: 'fontSize'}` edita `Text(style: TextStyle(…))`;
cria `TextStyle(...)` se ausente (com `const` quando possível) e, se o valor for uma expressão com
`copyWith` (ex.: `Theme.of(context).textTheme.bodyLarge`), gera `…bodyLarge?.copyWith(fontSize: …)`.

`EditResult.status`: `ok` (`newContent`, `edit` mínimo, `anchor`, `formatted`, `constRepaired`),
`noChange`, `needsDecision` (`options` → repetir com `strategy`), `refused` (`code`, ex.: `requiresInput`,
`expressionWouldBeOverwritten`, `requiredSlot`, `insideControlFlow`, `cannotDeleteRoot`), `rejected`
(`diagnostics` do analyzer — a edição não compilaria).

## 3. Agentes de IA ↔ code engine (MCP)

`designer_code_engine mcp [--project <raiz>] [--sdk <dart-sdk>]`: Model Context Protocol sobre stdio,
uma mensagem JSON-RPC 2.0 por linha (versões `2025-06-18`, `2025-03-26`, `2024-11-05`; o servidor
devolve a do cliente quando a suporta). Logs vão para o stderr. Capacidades: `tools`. Os resultados
trazem o JSON como texto e em `structuredContent`; o `screenshot` traz uma imagem PNG. Falhas do
domínio voltam como `isError: true`, com o código (`outsideProject`, `noLiveSession`, `unknownBinding`…).

| Ferramenta | Argumentos |
|---|---|
| `project`, `selection`, `hot_reload` | — |
| `outline` | `file` |
| `describe_widget` | `file, line, column, detail?: set\|all` |
| `palette` | `query?, group?` |
| `components` | `query?, file?` |
| `component_host` | `file, name, environment?, scenario?, arguments?` (sem `content`) |
| `bindings` | `file, line, column, property, path?` |
| `event_actions` | `file, line, column` |
| `edit` | `file, operation, params, dryRun?, reload?` (operações da seção 2) |
| `select_widget` | `file, line, column` |
| `screenshot` | `file?, line?, column?, maxSize?` |
| `attach` | `vmServiceUri` |

### `.dart_tool/flutter_designer/session.json` (schema 1)

Publicado pela extensão durante uma sessão (`flutterDesigner.agents.shareSession`):

```json
{
  "schema": 1, "active": true, "updatedAt": "…", "projectRoot": "…",
  "vmServiceUri": "ws://127.0.0.1:…/ws", "runtime": "designer|inspector", "mode": "design|run",
  "selection": {"file": "…/lib/x.dart", "line": 48, "column": 17, "widget": "ElevatedButton", "additional": []},
  "dirtyFiles": ["…"]
}
```

Ao terminar a sessão, `active: false`, sem URI nem arquivos sujos.
