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
`{protocolVersion, runtimeVersion, flutterVersion, dartVersion, platform, capabilities[], projectRoots, mode, selection}`.
Majors diferentes → erro `incompatibleProtocol` (a IDE mostra mensagem clara). Capabilities permitem
feature-detection por versões futuras.

### Métodos

| Método | Parâmetros | Resultado |
|---|---|---|
| `handshake` | ver acima | ver acima |
| `ping` | — | `{mode}` (renova o lease de DESIGN) |
| `setProjectRoots` | `roots` (JSON) | `{projectRoots}` |
| `setMode` | `mode: run\|design` | estado |
| `getState` | — | `{mode, selection, placement}` |
| `getTree` | — | `{fingerprint, nodeCount, roots: TreeNode[]}` |
| `getNode` | `id` ou `file,line,column[,occurrence]` | `NodeDetails` |
| `select` | idem | `{node}` |
| `selectRelative` | `direction: parent\|firstChild\|nextSibling\|previousSibling` | `{node}` |
| `clearSelection` | — | `{node:null}` |
| `highlight` | alvo ou nada | `{highlighted}` |
| `beginPlacement` | `token, label` | estado |
| `cancelPlacement` | — | estado |
| `simulatePointer` | `kind: tap\|hover\|drag, x, y[, toX, toY]` | estado (automação/E2E) |

`TreeNode = {id, type, location:{file,line,column}, occurrence, label?, children}`.
`NodeDetails` acrescenta `instances, widget, renderObject, size, constraints, rect, ancestors, childCount`.

### Eventos

| Evento | Dados |
|---|---|
| `ready` | versões |
| `modeChanged` | `{mode, reason}` (`ide`, `leaseExpired`) |
| `selectionChanged` | `{reason: pointer\|keyboard\|ide\|reload, node}` |
| `treeChanged` | `{fingerprint}` |
| `dropRequested` | `{token, label, target: DropTargetRef}` |
| `moveRequested` | `{node: NodeRef, target: DropTargetRef}` |
| `actionRequested` | `{action: delete\|duplicate\|undo\|redo\|openSource\|primaryEdit\|moveUp\|moveDown\|toggleMode, node}` |
| `reassembled` | `{selection}` (após hot reload) |

`DropTargetRef = {kind: list|into, parent, before, after, axis}` — expresso em nós *runtime*; o engine
mapeia cada vizinho para o elemento da lista que o contém, preservando `if`/`for`/spread.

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
| `projectInfo` | — | pubspec, assets, fontes, dependências |
| `generateEntrypoint` | `target?` | `{path, relativePath, runtimeDependencyPresent}` |
| `filesChanged` | `files[]` | — |
| `shutdown` | — | — |

`content` é o buffer atual do editor (com alterações não salvas); o engine usa overlay em memória.

### Operações de `edit`

| Operação | Parâmetros |
|---|---|
| `setProperty` | `target, name, value, overwriteExpression?` |
| `removeProperty` | `target, name` |
| `insertWidget` | `parent, slot?, before?, after?, index?, widget:{definitionId}\|{source}, arguments?, strategy?` |
| `deleteWidget` | `target` |
| `moveWidget` | `target, parent, slot?, before?, after?, index?, strategy?` |
| `moveSibling` | `target, direction: up\|down` |
| `duplicateWidget` | `target` |
| `wrapWidget` | `target, wrapper` (id de definição) |
| `unwrapWidget` | `target` |

Valores (`value`): `{kind:'literal', value}`, `{kind:'enum', value}`, `{kind:'preset', value, className?}`,
`{kind:'color', argb}`, `{kind:'colorRef', className, member}`, `{kind:'edgeInsets', mode, left, top, right, bottom}`,
`{kind:'duration', milliseconds}`, `{kind:'expression', source}`, `{kind:'null'}`.

`EditResult.status`: `ok` (`newContent`, `edit` mínimo, `anchor`, `formatted`, `constRepaired`),
`noChange`, `needsDecision` (`options` → repetir com `strategy`), `refused` (`code`, ex.: `requiresInput`,
`expressionWouldBeOverwritten`, `requiredSlot`, `insideControlFlow`, `cannotDeleteRoot`), `rejected`
(`diagnostics` do analyzer — a edição não compilaria).
