# ADR 0007 — Interceptação de entrada no Design Mode

**Status:** aceito

## Decisão
* `DesignerSurface` = `Stack(fit: expand)` com o app (sob `KeyedSubtree`) e uma `RenderDesignInput` por
  cima. Em RUN, `hitTest` retorna `false` → app recebe tudo. Em DESIGN, é opaca → `onTap`/`onPressed`/
  navegação não recebem eventos. Alternar modo não muda a estrutura acima do app → **estado preservado**
  (teste dedicado).
* Rolagem continua funcionando em DESIGN: o binding marca eventos `PointerSignal`/pan-zoom e a camada se
  torna transparente para eles.
* Teclado: `HardwareKeyboard` handler em DESIGN consome todas as teclas (mapeadas por `DesignerKeymap`) e o
  foco é removido ao entrar em DESIGN (TextField não recebe input de plataforma).
* Gestos: clique = selecionar; arrastar além do slop = mover (drop target calculado por estratégias de
  layout); clique duplo = editar propriedade principal; placement = clique confirma o drop.
* Ações estruturais são *pedidas* à IDE (`actionRequested`, `moveRequested`, `dropRequested`): o runtime
  nunca edita código.

## Consequências
Comportamento idêntico ao app normal em RUN. A camada é repaint boundary (overlay barato).
