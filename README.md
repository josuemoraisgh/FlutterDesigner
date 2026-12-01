# Flutter Designer

Editor visual para Flutter integrado ao VS Code. A **aplicação Flutter real, rodando em debug, é a superfície de design**; o **código Dart continua sendo a única fonte da verdade**.

```
Clique no app (DESIGN) ─► runtime identifica o widget (CreationLocation)
     ─► VS Code mostra propriedades (analyzer: tipos, defaults, docs)
     ─► edição semântica na AST ─► validação ─► dart format ─► save
     ─► hot reload ─► Flutter renderiza ─► seleção restaurada
```

Nada de renderer falso, XML, `.ui` ou JSON de layout: o designer **instancia, inspeciona, organiza e modifica** widgets; quem desenha é o Flutter.

## Estado atual (marco 1 — ciclo vertical)

Validado ponta a ponta contra um app Windows real (Flutter 3.50.1 / Dart 3.14):

| Etapa | Como foi validado |
|---|---|
| Iniciar sessão via VS Code + Dart-Code | `test/vscode` roda dentro de uma instância real do VS Code |
| Conectar ao runtime (VM Service, handshake versionado) | E2E + VS Code |
| DESIGN mode: clique seleciona e **não** dispara `onPressed` | testes de widget + E2E |
| Source mapping (arquivo/linha/coluna) e propriedades tipadas | E2E (`cadastro_cliente.dart:48:17`) |
| Editar propriedade → Dart muda só o necessário → hot reload → UI muda | E2E: `Padding` 16→32 em ~0,9 s, `TextField` x 16→32 |
| Undo (arquivo volta byte-idêntico) | E2E + VS Code |
| Inserir widget (palette → clique no app) e excluir | E2E |
| RUN mode: o mesmo botão funciona (`salvarCliente()`) | E2E |
| **Fase 2**: `style.fontSize` cria `TextStyle` e o texto real dobra de altura | E2E |
| **Fase 2**: closure de `onPressed` extraída para `_onLimparPressed()` | E2E + engine |
| **Fase 2**: preview PNG do widget selecionado, renderizado pelo Flutter | E2E + runtime |
| **Fase 2**: `Positioned` em Stack, BorderRadius, BoxConstraints, `copyWith` de tema, ícones | engine + runtime |
| **Fase 2**: preview real dos itens da paleta (TextField, Card, Chip… com o tema do app) | E2E + runtime |
| **Fase 2**: copiar/colar entre listas com imports; undo | E2E + engine |
| **Fase 2**: engine AOT empacotado; retry automático da corrida do build Windows | VS Code |
| **Fase 3**: viewport de telefone/escuro/texto 1.3× no app vivo (largura lógica 328, seleção sob escala) | E2E + runtime |
| **Fase 3**: multi-seleção → `setPropertyMany` numa transação (um undo) | E2E + engine |
| **Fase 3**: ações de evento (Navigate/SnackBar/Dialog/Pop) geradas como Dart | E2E + engine |
| **Fase 3**: `@Preview` oficial na paleta; inspetor de tema ao vivo | engine + E2E |
| **Fase 3**: converter `Row → Column` no app real (botões passam a empilhar); estático ↔ animado | E2E + engine |
| **Fase 3**: rotas descobertas (`routes:`/`GoRoute`) → `pushNamed`; design-time data para previews | engine |
| **Modo básico**: F5 comum (sem o runtime) → seleção pelo Inspector, editar → hot reload → UI, undo, preview | E2E básico + VS Code ("Plain F5") |
| **Data binding** (🔗): `Text('$salvos')` ligado ao `State`; ação `setState(() => salvos++)` gerada → o app real atualiza | E2E + engine |
| **Agentes de IA (MCP)**: o agente lê a seleção do usuário, captura a tela, edita com validação (o app recarrega) e aponta widgets que o designer seleciona | E2E (cliente MCP real) + engine + VS Code |
| **Qualquer pacote do pubspec, sem configuração**: adicionado ao `pubspec` → `pub get` automático → widgets na paleta, estado (provider, Bloc, Riverpod, GetX, MobX, signals, get_it, flutter_modular…), reatividade e valores de `BuildContext` deduzidos pela forma das APIs | engine + VS Code ("dependency pipeline") |
| **Component Designer**: índice de componentes descoberto sozinho (arquivo, tipo, herança, parâmetros), ▶ Preview / ✎ Design / 🐞 Debug sobre a classe → só o componente roda (host em `.dart_tool`), com valores de design gerados → DESIGN → `Text('Teste')` vira `'Novo teste'` no arquivo original → hot reload; erro vira painel legível + aviso na IDE | E2E (§62) + engine (§61) + runtime |

Veja [docs/architecture.md](docs/architecture.md), [docs/protocol.md](docs/protocol.md), os [ADRs](docs/adr/), o [registro de limitações](docs/limitations.md) e os [problemas de ambiente](docs/known-issues.md).

## Requisitos

* **Flutter 3.50 ou mais novo** (Dart 3.14). É a versão testada. Versões anteriores são recusadas pelo
  modo completo e só recebem aviso no modo básico.
* VS Code com a extensão Dart/Flutter (Dart-Code).
* Nenhuma marcação no código: qualquer projeto Flutter funciona, e qualquer pacote adicionado ao
  `pubspec` é analisado sozinho (view **Dependencies** mostra o que foi aprendido). `@Preview` e
  `flutter_designer.yaml` são opcionais (previews, dados de exemplo e correções de dedução).

Licença: [BSD-3-Clause](LICENSE).

## Agentes de IA

O agente produz e o usuário refina. O motor expõe um servidor **MCP**
(`dart run designer_code_engine mcp`). O VS Code 1.101+ o registra sozinho; para Claude Code e Cursor,
use **Flutter Designer: Configure AI Agents (MCP)**.

Os agentes usam as mesmas operações validadas do editor visual: `outline`, `describe_widget`,
`bindings`, `edit`… Eles também enxergam o que o usuário selecionou no app (`selection`), capturam a
tela (`screenshot`) e apontam widgets (`select_widget`). Para qualquer chat, há **Copy Selection for AI
Chat**. Guia: [docs/agents.md](docs/agents.md).

## Estrutura

```
packages/
  flutter_designer_runtime/   Pacote Flutter (dev_dependency, só debug): binding, overlay,
                              hit-test, drop targets, protocolo sobre o VM Service.
  designer_code_engine/       Dart + analyzer: localizar widgets, descrever propriedades,
                              edições semânticas validadas, registry, imports, formatação.
                              Daemon JSON-RPC (stdio).
  vscode_extension/           Extensão VS Code (TypeScript). core/ sem dependência de
                              `vscode` (testável em Node); vscode/ só adaptadores e views.
examples/cadastro_app/        App de exemplo usado nos testes ponta a ponta.
docs/                         Arquitetura, protocolo, ADRs, limitações.
```

## Usando

1. Abra um projeto Flutter no VS Code (com a extensão Dart/Flutter instalada).
2. `Flutter Designer: Start Design Session` (ícone na Activity Bar). Na primeira vez, a extensão
   oferece adicionar `flutter_designer_runtime` como **dev_dependency**.
3. A extensão gera `.dart_tool/flutter_designer/designer_main.dart` (instala o binding do designer e
   chama o seu `main()` sem modificá-lo) e inicia uma sessão de debug normal do Dart-Code.
4. Alterne **RUN | DESIGN** pela barra de status (`Ctrl+Alt+D`). Em DESIGN: clique seleciona, `Esc`
   seleciona o pai, `Delete` exclui, `Ctrl+D` duplica, `Ctrl+Z`/`Ctrl+Shift+Z` desfaz/refaz, arrastar
   reordena, setas navegam na hierarquia, `F12` abre o código.
5. Palette: clique em um widget (◎) e clique no app onde inseri-lo, ou arraste para a Widget Tree.

O `lib/main.dart` e os builds release não são tocados: o runtime só é importado pelo entrypoint
gerado, e é `dev_dependency`.

### Um componente sozinho (Component Designer)

Acima de cada classe de widget do projeto aparecem **▶ Preview · ✎ Design · 🐞 Debug**. O designer gera
`.dart_tool/flutter_designer/component_main.dart` e roda **só aquele componente**, num `MaterialApp`,
`CupertinoApp` ou ambiente mínimo detectado. Os parâmetros obrigatórios recebem valores de design:
* texto a partir do nome;
* números, cores, ícones, enums e callbacks vazios;
* instâncias que a classe oferece (`static const exemplo`);
* fábricas do projeto (`previewCliente()`);
* construção pelo construtor.

O que não dá para deduzir é perguntado. Em DESIGN, as edições vão para o arquivo original, com hot
reload e debug como no app. Também há `Flutter Designer: Preview/Design/Debug Component` (busca com
recentes) e `Run Component Scenario…`.

Ajustes opcionais no `flutter_designer.yaml`:

```yaml
factories:                 # instâncias de design por tipo
  Cliente: "Cliente(id: 1, nome: 'João Silva')"
wrappers:                  # dependências que o componente lê da árvore
  - wrap: "ChangeNotifierProvider(create: (_) => CartModel(), child: $child)"
    imports: [package:provider/provider.dart, package:meu_app/cart.dart]
widgets:
  - class: ClienteCard
    environment: material  # material | cupertino | minimal
    designTimeData: { cliente: "Cliente(id: 1, nome: 'Ana')" }
    scenarios:
      - name: Nome longo
        designTimeData: { cliente: "Cliente(id: 2, nome: 'Maria Aparecida dos Santos')" }
```

Funções `@Preview` oficiais que constroem o componente também viram cenários.

**Dentro do contexto do app** (ambiente `app`): quando o componente lê algo que só o app fornece
(`context.watch<T>()`, `AppInfo.of(context)`, `ref.watch`…), o designer roda o `main()` real do app e
mostra o componente como uma página por cima. Assim ele recebe as dependências, o tema e as
localizações reais, sem configuração. O design continua focado só no componente. Para escolher à mão:
`Flutter Designer: Run Component in Environment…`, ou a ação "Retry in App Context" no aviso de erro.

### Ferramentas oficiais dentro do designer

Por composição, sem fork, na versão do SDK do usuário:
* **Inspector (DevTools)** embutido no container do designer. Selecionar no designer seleciona no
  Inspector e vice-versa.
* **Flutter Sidebar** com dispositivos e sessões, ligado ao Dart-Code.
* **⊕ @Preview** acima de cada componente: escreve `@Preview` oficiais com variações (claro, escuro,
  texto 2×, telefone, tablet) e abre o Widget Preview do Flutter.
* **Sem app rodando**, o painel de propriedades e a árvore seguem o cursor no código, com os mesmos
  editores, validação e undo.

## Instalar a extensão (.vsix)

```bash
cd packages/vscode_extension && npm install && npm run package   # gera flutter-designer-<versão>.vsix
code --install-extension flutter-designer-<versão>.vsix
```

O pacote inclui o code engine compilado (AOT) e uma cópia do runtime. Requer a extensão Dart/Flutter.

## Desenvolvimento e testes

```bash
# runtime (testes de widget: design mode, hit-test, drop, teclado, protocolo)
cd packages/flutter_designer_runtime && flutter test

# code engine (analyzer real contra a fixture; inclui validar TODOS os templates do catálogo)
cd packages/designer_code_engine && dart test

# extensão: unitários do core
cd packages/vscode_extension && npm install && npm test

# ponta a ponta (sobe o app de exemplo de verdade)
cd packages/vscode_extension && npm run e2e -- --no-impeller        # --device windows (padrão)
cd packages/vscode_extension && npm run e2e:basic -- --no-impeller  # modo básico: app com lib/main.dart normal
cd packages/vscode_extension && npm run e2e:component -- --no-impeller  # componente isolado e no contexto do app
cd packages/vscode_extension && npm run e2e:tools -- --no-impeller  # Inspector oficial: seleção nos dois sentidos
cd packages/vscode_extension && npm run e2e:source                  # propriedades pelo cursor, sem app

# dentro de uma instância real do VS Code com Dart-Code
cd packages/vscode_extension && npx tsc -p . && node out/test/vscode/runVsCodeTests.js --no-impeller
```

`--no-impeller` só é necessário em máquinas sem dispositivo D3D11/Metal/Vulkan (ex.: algumas sessões RDP) —
veja [known-issues](docs/known-issues.md).
