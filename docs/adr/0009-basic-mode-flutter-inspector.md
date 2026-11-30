# ADR 0009 — Modo básico via Flutter Inspector (apps sem o runtime do designer)

**Status:** aceito

## Contexto
O caminho completo exige o entrypoint gerado e o `flutter_designer_runtime` (ADR 0001). Mas o usuário
muitas vezes aperta F5 com a configuração normal. O §13/§77 pede reaproveitar o Flutter Inspector e o
DevTools em vez de reimplementar.

## Decisão
* A `DesignSession` depende da interface `DesignerRuntime` (inversão de dependência), não do cliente
  concreto. Há duas implementações:
  * `RuntimeClient`: o runtime completo do designer;
  * `InspectorRuntime`: só extensões `ext.flutter.inspector.*`, presentes em todo app Flutter em debug.
* O `InspectorRuntime` usa:
  * `show` para o modo de seleção nativo do Flutter (DESIGN/RUN);
  * eventos `navigate` no stream `ToolEvent` (arquivo, linha e coluna do widget do projeto mais próximo)
    para a seleção;
  * `getRootWidgetTree` (árvore resumida com `creationLocation`, depois de `addPubRootDirectories`) para
    a árvore;
  * `setSelectionById` para selecionar a partir da IDE;
  * `getLayoutExplorerNode` para o tamanho;
  * `screenshot` para o preview.
* Ids do Inspector morrem junto com o seu *object group*, que é recriado a cada refresh. Por isso o
  runtime guarda a localização de cada id e re-resolve ids antigos pela árvore atual.
* O runtime declara as **capacidades** que tem. Sem `reassembleEvents`, o `ReloadCoordinator` usa o
  retorno da chamada de reload (o `reloadSources` do flutter_tools só retorna após o reassemble). Sem
  `viewport` e `palettePreviews`, a UI esconde esses recursos. As operações não suportadas falham com
  `RuntimeError('unsupported')` e uma mensagem que aponta "Start Design Session".
* O `SessionManager` usa o runtime completo nas sessões lançadas pelo designer. Em qualquer outra sessão
  Flutter, se o runtime do designer não aparecer em ~6 s, cai para o modo básico.

## Consequências
* Funciona em qualquer app Flutter em debug: seleção no app, propriedades tipadas, edição semântica
  validada, hot reload, undo e preview, sem tocar no projeto.
* Não existe no modo básico (exige o runtime do designer): overlay próprio, inserir clicando no app,
  arrastar para mover, atalhos de teclado no app, multi-seleção, viewport, previews da paleta e tema.
* Validado por `test/e2e/basicMode.ts` (app com `lib/main.dart` normal) e pela sessão "Plain F5" no
  teste de integração do VS Code.
