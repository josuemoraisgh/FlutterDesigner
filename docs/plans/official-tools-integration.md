# Plano — Ferramentas oficiais dentro do Flutter Designer

Decisão em [ADR 0013](../adr/0013-official-tools-by-composition.md): composição, sem fork, licença
BSD-3-Clause. Fases na ordem aprovada; cada uma termina com testes ponta a ponta e o registro de
limitações atualizado.

| Fase | Entrega | Tamanho | Estado |
|---|---|---|---|
| 1. Decisões | Composição; licença BSD-3-Clause (LICENSE na raiz e nos pacotes); checagem de marca pendente | P | Feito (falta a marca) |
| 2. Spike | Confirmar: embutir páginas do DevTools numa webview (servidor `dart devtools`, URL embutida); obter o DTD; controlar `flutter widget-preview` (`--machine`) | P | A fazer |
| 3. Inspector | Painel "Inspector" no container do designer, seleção sincronizada nos dois sentidos | M | A fazer |
| 4. Widget Preview | Galeria de componentes; variações do selecionado (claro/escuro, M2/M3, tamanhos, escala de texto); gerar `@Preview` a partir do selecionado | M–G | A fazer |
| 5. Sidebar | Dispositivos e sessões na view de sessão; links do DevTools | P–M | A fazer |
| 6. Propriedades | O painel de propriedades segue o cursor no código (sem sessão aberta) | P | A fazer |
| 7. Upstream | Contribuir o que for genérico | contínuo | — |

Riscos: os parâmetros de incorporação do DevTools não são contrato público (detectar e cair no
Dart-Code); o Widget Preview ainda é experimental; consumo de memória de várias webviews Flutter web.
