# Plano — Ferramentas oficiais dentro do Flutter Designer

Decisão em [ADR 0013](../adr/0013-official-tools-by-composition.md): composição, sem fork, licença
BSD-3-Clause. Fases na ordem aprovada; cada uma termina com testes ponta a ponta e o registro de
limitações atualizado.

| Fase | Entrega | Tamanho | Estado |
|---|---|---|---|
| 1. Decisões | Composição; licença BSD-3-Clause (LICENSE na raiz e nos pacotes); checagem de marca pendente | P | Feito (falta a marca) |
| 2. Spike | Embutir páginas do DevTools numa webview; obter o DTD; controlar `flutter widget-preview` | P | **Feito** (30/11/2026) |
| 3. Inspector | Painel "Inspector" no container do designer, seleção sincronizada nos dois sentidos | M | **Feito** (30/11/2026) |
| 4. Widget Preview | Gerar `@Preview` a partir do componente, com variações; abrir o Widget Preview oficial | M–G | **Feito** (30/11/2026); galeria própria: ver L-059 |
| 5. Sidebar | Dispositivos e sessões (página oficial `editorSidebar`) no container do designer | P–M | **Feito** (30/11/2026) |
| 6. Propriedades | O painel de propriedades segue o cursor no código (sem sessão aberta) | P | **Feito** (30/11/2026) |
| 7. Upstream | Contribuir o que for genérico | contínuo | — |

Riscos: os parâmetros de incorporação do DevTools não são contrato público (detectar e cair no
Dart-Code); o Widget Preview ainda é experimental; consumo de memória de várias webviews Flutter web.

## Resultado do spike (fase 2)

Medido com Flutter 3.50.1, Dart 3.14.0, DevTools 2.61.0 e Dart-Code 3.146.0, no Windows.

* **DevTools.**
  * `dart devtools --machine --port=0 --no-launch-browser [--dtd-uri=…]` sobe em cerca de 0,7 s. O
    endereço vem no evento JSON `server.started`.
  * As páginas `inspector`, `editorSidebar` e `propertyEditor` respondem 200, sem `X-Frame-Options`
    nem CSP, então podem ficar num `<iframe>`.
  * Parâmetros confirmados no código compilado: `embedMode=one|many` (e o antigo `embed=true`), `ide`,
    `theme`, `backgroundColor`, `fontSize`, `uri` (VM service) e `dtdUri`. Há também
    `api/getDtdUri` no servidor.
* **DTD.**
  * `dart tooling-daemon --machine` sobe em cerca de 0,9 s.
  * `dart tooling-daemon --list --machine` lista os DTDs da máquina com `workspaceRoot`. Assim o
    designer acha o DTD do Dart-Code do workspace sem API privada; é esse DTD que oferece os serviços
    do editor (pular para o código a partir do Inspector, dispositivos e sessões no Sidebar).
* **Widget Preview.**
  * `flutter widget-preview start` tem opções ocultas para IDEs: `--machine`, `--web-server`,
    `--dtd-url` e `--no-launch-previewer`.
  * Medido: em `--machine` emite eventos `widget_preview.*` (`initializing`, `logMessage`), conecta
    ao DTD e cria o scaffold em `<projeto>/.widget_preview` (fora do `.dart_tool`, comportamento da
    ferramenta oficial). Com `--no-launch-previewer` não publicou URL em 7 min (build web frio). Por
    isso, hospedar dentro do container fica para depois (L-059).
  * O Dart-Code 3.146 já o hospeda (`flutter.showWidgetPreview`, view `sidebarWidgetPreview`).
    Composição: o designer gera os `@Preview` e delega a exibição ao Dart-Code.
  * O `@Preview` aceita várias anotações por função e os parâmetros `brightness`, `size`,
    `textScaleFactor`, `theme`, `wrapper` e `localizations`.
* **Seleção com o Inspector.** Sincronizada dentro do app, pela API pública do framework, sem
  depender dos internos do DevTools:
  * `WidgetInspectorService.instance.selection` é um `ChangeNotifier` com `currentElement` público;
  * `developer.inspect` é o que o Inspector do DevTools acompanha;
  * `ext.flutter.inspector.setSelectionById` é o que o DevTools chama num clique.

## O que foi entregue

* **Inspector (fase 3).**
  * View "Inspector (DevTools)" no container do designer: o servidor DevTools do SDK do usuário,
    iniciado sob demanda, com o DTD do Dart-Code quando houver.
  * No runtime, `InspectorSelectionSync` sincroniza a seleção nos dois sentidos, com proteção contra
    eco e o motivo `inspector`.
  * E2E no app real (`npm run e2e:tools`).
* **Widget Preview (fase 4).**
  * Operação `addPreview` no motor, pela AST e dentro da transação: uma função `@Preview` com uma
    anotação por variação (claro, escuro, texto 2×, telefone, tablet).
  * Os valores de design são os mesmos da Component Session.
  * CodeLens "⊕ @Preview", `Add @Preview for Component` e `Open Widget Preview` (delega ao Dart-Code).
* **Sidebar (fase 5).** View "Flutter Sidebar" com a página oficial `editorSidebar`, ligada ao DTD do
  Dart-Code.
* **Propriedades seguindo o cursor (fase 6).**
  * `SourceRuntime`: sem app, o widget em volta do cursor é selecionado.
  * O painel de propriedades e a árvore funcionam sobre o código, com a mesma `DesignSession`
    (transação, undo).
  * Configuração: `flutterDesigner.propertiesFollowCursor`.
  * Teste com o motor real (`npm run e2e:source`).
