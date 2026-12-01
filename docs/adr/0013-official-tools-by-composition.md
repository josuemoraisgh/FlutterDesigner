# ADR 0013 — Ferramentas oficiais por composição (sem fork) e licença BSD-3-Clause

**Status:** aceito (30/11/2026)

## Contexto
O pedido: ter o Inspector do DevTools, o Widget Preview, o Flutter Sidebar e o Property Editor num só
lugar, reaproveitando o que já está bom, em vez de espalhado entre várias extensões.

Fatos considerados:
* O Inspector, o Property Editor e o Sidebar são páginas do DevTools (app Flutter web, BSD-3-Clause),
  embutidas no VS Code pelo Dart-Code (MIT).
* O Widget Preview faz parte do `flutter_tools` (BSD-3-Clause).
* O Property Editor edita pelo Analysis Server, que faz parte do SDK do Dart.
* O DevTools vem com cada versão do SDK, porque seus protocolos mudam junto com ela.

## Decisão
* **Não fazer fork.** Um fork ficaria defasado a cada versão do Flutter. Forkar o Dart-Code exigiria
  desinstalar o original (mesmo tipo de debug, mesmo servidor de linguagem).
* **Composição.** A extensão do Flutter Designer é o painel único e hospeda as ferramentas oficiais
  sem modificá-las, na versão do SDK do usuário e sincronizadas com a seleção do designer:
  * o Inspector embutido;
  * o Widget Preview integrado à galeria e às variações de tema, tamanho e estado;
  * os dados do Sidebar na nossa view de sessão.
* **Property Editor:** o nosso continua o principal (objetos, binding, eventos, slots, validação) e
  passa a seguir também o cursor no código. O oficial é redundante.
* **Reuso de código** só onde for pequeno e estável, com os avisos de licença em
  `THIRD_PARTY_NOTICES`. Melhorias genéricas vão como contribuição para o projeto de origem.
* **Licença do Flutter Designer: BSD-3-Clause**, a mesma do Flutter e do DevTools. É compatível com
  o MIT do Dart-Code e facilita contribuir de volta.

## Consequências
* Plano de execução em [plans/official-tools-integration.md](../plans/official-tools-integration.md).
* Dependemos do Dart-Code e de parâmetros de incorporação do DevTools, que não são contrato público:
  detectar recursos e, se falhar, abrir pelo Dart-Code.
* "Flutter" e "Dart" são marcas do Google. O nome do produto deve seguir as diretrizes de marca do
  Flutter (verificar antes de publicar).

## Atualização (30/11/2026): fases 2–6 implementadas
Resultado do spike e entregas em [plans/official-tools-integration.md](../plans/official-tools-integration.md).
Decisões que a implementação fixou:
* **A seleção com o Inspector é sincronizada dentro do app** (`InspectorSelectionSync`), pela API
  pública do framework (`InspectorSelection.currentElement`, `developer.inspect`). Não se usa o
  protocolo interno do DevTools, e o mesmo mecanismo serve a qualquer cliente do Inspector (DevTools,
  IntelliJ).
* **Um servidor DevTools por janela, do SDK do usuário**, iniciado só quando uma view embutida aparece.
  Ele reaproveita o DTD do Dart-Code, achado por `dart tooling-daemon --list`, sem API privada.
* **Widget Preview:** o designer escreve `@Preview` oficiais (operação `addPreview`, pela AST) e
  delega a exibição ao Dart-Code, que já gerencia o `flutter widget-preview`. Hospedar o previewer
  dentro do container fica para depois (L-059).
* **Propriedades sem app:** um terceiro `DesignerRuntime` (`SourceRuntime`) faz a mesma
  `DesignSession` funcionar sobre o código. Ele substitui o que o Property Editor oficial faria, com
  os editores do designer.

