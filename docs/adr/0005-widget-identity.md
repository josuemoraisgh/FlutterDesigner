# ADR 0005 — Identidade de widgets entre runtime, AST, reload e árvore

**Status:** aceito

## Decisão
Identidade composta:

| Camada | Identificador | Vida útil |
|---|---|---|
| Runtime | `id` (`NodeRegistry`: `Expando` + `WeakReference<Element>`) | enquanto o Element existir (sobrevive a hot reload se o tipo não mudar) |
| Fonte | `(arquivo, linha, coluna)` do nome do construtor | até a próxima edição; o engine devolve a nova âncora |
| Instâncias | `occurrence` = índice em pré-ordem entre nós com a mesma location | estável enquanto a estrutura dinâmica não mudar |

Após editar, a sessão re-seleciona por `(location nova, occurrence)`; após hot restart (novo isolate, ids
novos) usa a última location conhecida. `findByLocation` cai para a ocorrência mais próxima se a lista
encolheu.

## Consequências
Seleção persiste através de edições e reloads (verificado no E2E: `Padding` continua selecionado após o
reload). Ids nunca são persistidos.
