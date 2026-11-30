# ADR 0002 — Source mapping via `CreationLocation` + AST

**Status:** aceito

## Contexto
Precisamos ir de pixel → Element → widget → arquivo/linha/coluna → nó da AST (§13). O Inspector usa o
campo privado `_location` injetado pelo transform `--track-widget-creation` (padrão em debug).

## Decisão
* Runtime: `dart:developer` `CreationLocation.of(widget)` — **API pública** (Dart 3.14), sem acessar membros
  privados do Inspector. Hit-test geométrico com a mesma semântica do Inspector; `debugCreator` liga
  RenderObject → Element.
* Engine: a coluna reportada é a do **nome do construtor** (verificado por teste de widget), então o
  `NodeLocator` procura o `InstanceCreationExpression` cuja `constructorName.offset` (ou `const`) coincide.
* Âncoras após edição são remapeadas por edições e por formatação (contagem de caracteres significativos).

## Alternativas descartadas
Índices de árvore (quebram com qualquer mudança), keys (nem todo widget tem), IDs do Inspector (efêmeros).

## Consequências
Robusto a reformatação e a edições em outras partes do arquivo. Widgets criados por helpers/loops mapeiam
para a expressão-template; o runtime informa `occurrence`/`instances` para distinguir instâncias.
