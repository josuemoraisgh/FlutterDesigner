# ADR 0014 — Component Designer: um componente rodando sozinho

**Status:** aceito (30/11/2026)

## Contexto
O designer usava só o app inteiro como superfície. O complemento
([requirements/component-designer.md](../requirements/component-designer.md)) pede:
* um índice de componentes descoberto sozinho;
* rodar **uma classe visual isolada** (Component Session), com DESIGN, hot reload e debug iguais aos da
  sessão do app;
* nada de poluir o projeto nem exigir anotações.

## Decisão
* **Um host gerado, não um modo especial do runtime.** O motor gera
  `.dart_tool/flutter_designer/component_main.dart`, um entrypoint de debug que:
  * instala o mesmo `DesignerBinding` (com `component:`);
  * roda `runApp(DesignerComponentHost())`.

  O componente é criado dentro do `build` do host, então o hot reload reaplica até os argumentos.
  Como o host mora em `.dart_tool` (já excluído do `ProjectScope`), só o conteúdo do componente vira
  nó de design. As edições vão para o arquivo original. O `lib/` nunca é tocado.
* **Ambientes são estratégias** (`HostEnvironment`: Material, Cupertino, Minimal). `auto` escolhe
  Cupertino só quando as bibliotecas do componente usam Cupertino e nunca Material. Uma tela (o `build`
  dela ou do seu `State` retorna `Scaffold`) não ganha outro `Scaffold`.
* **Valores de design por uma cadeia de provedores** (`PreviewValueProvider`), do mais explícito ao
  gerado:
  1. `factories:` do yaml;
  2. fábricas Dart do projeto (`previewCliente()`, `sampleX`);
  3. valores básicos (texto a partir do nome, números, cores, ícones, enums, datas, coleções);
  4. callbacks vazios;
  5. `Placeholder`;
  6. instâncias que a própria classe oferece (`static const exemplo`, `Cliente.sample()`);
  7. construção pelo construtor (profundidade 3).

  O que nada fornece é **informado** (`missing`), nunca inventado. A IDE pergunta a expressão.
* **Cenários:**
  * o `designTimeData` e os `scenarios:` do `flutter_designer.yaml`;
  * funções `@Preview` oficiais que constroem o componente, com o `wrapper:` delas.

  Não criamos anotação própria: a oficial do Flutter já existe.
* **Validação antes de rodar.** O host é resolvido pelo analyzer num caminho virtual em `lib/`, sem os
  imports do designer. Um host que não compila vira `invalidHost` com os problemas, e nada é escrito.
* **Dependências da árvore** (`context.watch<T>()`, `ref.watch`) são diagnosticadas com as APIs
  deduzidas dos pacotes (ADR 0012), sem nomes de tecnologias. O usuário as fornece com `wrappers:`.
* **Erros do componente:** o runtime troca a caixa vermelha por `ComponentErrorView` e publica
  `componentError`. A IDE mostra o erro com ações (detalhes, abrir o código, hot restart).
* **Na IDE:**
  * CodeLens ▶ Preview / ✎ Design / 🐞 Debug sobre cada componente;
  * busca com recentes;
  * cenários.

  Todos usam o mesmo launcher e a mesma `DesignSession` do app: Component Session e Application
  Session compartilham toda a infraestrutura.

## Consequências
* Executar um componente é um `flutter run` do host, por isso trocar de componente reinicia (L-053).
* O "Application Context", isto é, reaproveitar os providers e o `main()` do app, fica para depois
  (L-045). As outras lacunas estão registradas em L-045 a L-053.
* Agentes recebem o índice e o host pelas ferramentas MCP `components` e `component_host`.

## Atualização (30/11/2026): Application Context
* **Ambiente `app`.** O host chama o `main()` real do app (`import '<target>' as app; await app.main()`)
  e entrega ao `DesignerBinding` o `componentPage`.
  * O runtime (`ApplicationContextHost`) espera o primeiro `Navigator` do app e empurra o componente
    como página (`PageRouteBuilder`, sem transição).
  * O componente vê tudo o que o app pôs acima do Navigator: dependências de qualquer tecnologia,
    tema, localizações, router. O designer não precisa saber qual pacote fez o quê.
* **Foco do design.** O `DesignerController` ganha uma raiz de foco: árvore, hit test, seleção e
  inserção ficam restritos à página. Se ela sair da pilha, o designer volta ao app inteiro.
* **Escolha automática.** Em `auto`, o ambiente é `app` quando o componente lê dependências da árvore
  e nenhum `wrappers:` as fornece. O resultado diz o porquê (`environmentReason`).
* **O que entra no diagnóstico.** `X.of(context)` de classes fora do SDK e
  `dependOnInheritedWidgetOfExactType<T>()` também contam (L-049).
* **Alternativas descartadas.**
  * Copiar as instruções do `main()` para o host: falha com nomes privados e locais.
  * Reconstruir os providers do `runApp` a partir do AST: exigiria conhecer cada tecnologia, o
    contrário do ADR 0012.

  Rodar o `main()` real é genérico. O custo é a tela inicial também ser construída (L-055) e uma
  navegação do app poder cobrir a página (L-056).

