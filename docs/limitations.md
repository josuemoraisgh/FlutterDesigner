# Registro de limitações

Este documento é a **lista única** das limitações conhecidas do Flutter Designer. Ele existe para
decidir, rodada a rodada, o que atacar.

**Regras**
* Cada limitação tem um **ID estável** (`L-NNN`). IDs nunca são reutilizados.
* Uma limitação resolvida **não é apagada**: recebe 🟢, a data, o commit e como foi resolvida.
* Uma limitação nova entra no fim da lista da sua área e na tabela-resumo.
* Ao resolver só uma parte, marque 🟡 e diga o que falta.

**Legenda:** 🔴 aberta · 🟡 parcial · 🟢 resolvida · ⚪ por decisão (comportamento intencional;
registrado para revisão).

Estado da base: branch `feature/app-context` (30/11/2026), sobre o commit `8a3def6` (release v0.2.0).

## Resumo

| ID | Área | Limitação | Status |
|---|---|---|---|
| L-001 | Edição | Mover um widget para um pai declarado em outro arquivo | 🔴 |
| L-002 | Edição | Painel mostra valores compostos só até 2 níveis; `copyWith` só no último nível | 🔴 |
| L-003 | Edição | Editor de objeto só para uma lista fixa de tipos (TextStyle, BoxDecoration…) | 🟢 |
| L-004 | Edição | Não adiciona nem remove argumentos posicionais ausentes | 🔴 |
| L-005 | Edição | Em `for`/spread/`if`: edita o molde (todas as instâncias); excluir/duplicar recusados | 🔴 |
| L-006 | Edição | Colar código que usa membros locais da origem é rejeitado | ⚪ |
| L-007 | Edição | Conversão de widget mantém todos os argumentos; destino incompatível é rejeitado | 🔴 |
| L-008 | Edição | Multi-seleção: só propriedades de 1º nível comuns; eventos e estrutura no primário | 🔴 |
| L-009 | Edição | Widgets montados dentro de pacotes não são editáveis | ⚪ |
| L-010 | Edição | "Extract as Widget" depende do Dart-Code (Analysis Server) | 🟡 |
| L-011 | Navegação | Rotas descobertas só sintaticamente (literais) | 🔴 |
| L-012 | Paleta | Previews gerados ao iniciar; widgets novos pedem "Refresh"; itens sem tamanho ficam sem imagem | 🔴 |
| L-013 | Paleta | Widgets de pacotes só aparecem após descoberta manual, pacote a pacote | 🟢 |
| L-014 | Modo básico | Sem overlay, inserção por clique, arraste, atalhos, multi-seleção, viewport, previews e tema | ⚪ |
| L-015 | Modo básico | Pode haver reload duplo com o hot-reload-on-save do Dart-Code | 🔴 |
| L-016 | Modo básico | Versão do Flutter/Dart desconhecida no handshake | 🔴 |
| L-017 | State | Provider só reconhece `ChangeNotifier`s; `Provider<T>` de classe comum não aparece | 🟢 |
| L-018 | State | *Families* do Riverpod não são listadas | 🔴 |
| L-019 | State | Ações de métodos pedem só os parâmetros obrigatórios | 🔴 |
| L-020 | State | Sem suporte a GetX, MobX, signals, get_it e outras abordagens | 🟢 |
| L-021 | Binding | Só 2 níveis de membros e só tipos do projeto (`Theme.of(context)…` não aparece) | 🟢 |
| L-022 | State | Integrações de estado escritas em código: projeto e pacotes não podem ensinar novas | 🟢 |
| L-023 | Agentes | Primeira chamada MCP leva ~20 s (aquecimento do analyzer) | 🔴 |
| L-024 | Agentes | `select_widget` e `screenshot` exigem a sessão completa | 🔴 |
| L-025 | Agentes | Edições do agente não entram no undo do designer | 🔴 |
| L-026 | Agentes | `.mcp.json`/`.cursor/mcp.json` gerados têm caminhos absolutos | 🔴 |
| L-027 | Temas | Não alterna M2/M3 nem temas alternativos ao vivo; inspetor de tema só leitura | 🔴 |
| L-028 | Estados | Não visualiza estados de widget (hover, pressed, disabled, erro) | 🔴 |
| L-029 | Animações | Sem editor de animações explícitas (AnimationController, Tween, Hero) | 🔴 |
| L-030 | Responsivo | Sem suporte a breakpoints (LayoutBuilder/MediaQuery) além do viewport | 🔴 |
| L-031 | Acessibilidade | Sem ferramentas dedicadas (Semantics, ordem de foco, área de toque) | 🔴 |
| L-032 | Plugins | Pacotes só declaram widgets/metadados; não trazem editores, codecs, operações | 🟡 |
| L-033 | Plataformas | Validado só no Windows desktop | 🔴 |
| L-034 | Versões | Flutter < 3.50 não suportado | ⚪ |
| L-035 | Distribuição | Runtime vai como dependência `path:` para a cópia dentro da extensão | 🔴 |
| L-036 | Distribuição | Licença da extensão não definida | 🟢 |
| L-037 | Dedução | Reativo × não reativo decidido pela convenção de nome (`watch`, `listen`…) | 🟡 |
| L-038 | Dedução | Compilar não garante que o objeto registrado existe naquele ponto da árvore em execução | 🔴 |
| L-039 | Dedução | Membros herdados de pacotes por classes do projeto ficam ocultos (exceto `value`/`state`/`data`) | ⚪ |
| L-040 | Dedução | Tipos genéricos registrados (`Provider<List<Item>>`) não viram assunto de busca | 🔴 |
| L-041 | Dedução | Valores de contexto do SDK limitados: sem temas de componente, profundidade 2, nunca para texto | ⚪ |
| L-042 | Dependências | `pub get` automático depende de `flutterDesigner.autoPubGet` e de rede/cache; falhas só no log | 🟡 |
| L-043 | Edição | Editor de objeto genérico exige classe `const`/`@immutable` sem posicionais obrigatórios | ⚪ |
| L-044 | Integração | Inspector, Widget Preview e Sidebar oficiais ainda não estão dentro do designer | 🟡 |
| L-045 | Componentes | Sem ambiente "Application Context" (reusar providers e inicialização do app) | 🟢 |
| L-046 | Componentes | O host isolado usa o tema padrão, não o tema do app | 🟡 |
| L-047 | Componentes | Valores digitados para parâmetros sem valor não são salvos no `flutter_designer.yaml` | 🔴 |
| L-048 | Componentes | Sem favoritos (só recentes) e sem grafo de componentes | 🔴 |
| L-049 | Componentes | Diagnóstico de dependências olha só a classe do componente (e seu `State`) | 🟡 |
| L-050 | Componentes | Do `@Preview` só valem `name` e `wrapper`; cenários `@Preview` fora do índice | 🔴 |
| L-051 | Componentes | Componente de pacote local só roda se o pacote tiver as pastas de plataforma | 🔴 |
| L-052 | Componentes | Preview, Design e Debug são todos sessões de debug (mudam só o modo inicial e o foco) | ⚪ |
| L-053 | Componentes | Trocar de componente exige um novo `flutter run` | 🔴 |
| L-054 | Testes | §63 (adicionar/remover pacote atualiza a paleta) sem teste de integração dentro do VS Code | 🔴 |
| L-055 | Componentes | No contexto do app, a tela inicial do app também é construída (por trás do componente) | ⚪ |
| L-056 | Componentes | No contexto do app, uma navegação do próprio app depois da partida pode cobrir o componente | 🔴 |
| L-057 | Integração | Os parâmetros de incorporação do DevTools não são contrato público | 🔴 |
| L-058 | Integração | O Sidebar embutido depende do DTD do Dart-Code | ⚪ |
| L-059 | Integração | O Widget Preview abre no Dart-Code (fora do container); sem variação M2/M3; sem galeria própria | 🔴 |
| L-060 | Edição | Sem app (propriedades pelo cursor): sem preview, sem inserir clicando, árvore só do arquivo atual | ⚪ |
| L-061 | Testes | As webviews embutidas (iframe dentro do VS Code) não têm teste automatizado de renderização | 🔴 |
| L-E01 | Ambiente | Impeller sem fallback de software (RDP/VM sem D3D11) | ⚪ externo |
| L-E02 | Ambiente | Corrida no build nativo Windows (C1083) | ⚪ externo |

---

## Edição de código

### L-001 — Mover para outro arquivo · 🔴
Mover um widget para um pai declarado em outro arquivo é recusado com mensagem.
**Caminho:** operação composta em dois arquivos, levando os imports e verificando que o widget não usa
membros locais da origem. Transação atômica com rollback dos dois.

### L-002 — Profundidade de valores compostos · 🔴
O painel mostra aninhamento até 2 níveis (`Text › style › …`), e `copyWith` só no último nível.
**Caminho:** carregar níveis sob demanda ao expandir, e `copyWith` encadeado.

### L-003 — Editor de objeto para lista fixa de tipos · 🟢 30/11/2026 (commit `2ac9732`)
Só TextStyle, BoxDecoration, InputDecoration, bordas, BoxShadow, Offset e Size tinham editor de objeto.
**Resolvido:** `CompositeTypes.isEditable` aceita qualquer classe de valor do projeto, de pacotes ou do
SDK (concreta, não widget, construtor com parâmetros nomeados, `const` ou `@immutable`). Recursos
(`Listenable`, `dispose()`) nunca são criados inline. Testes: `test/value_editors_test.dart`. Ver
L-043.

### L-004 — Argumentos posicionais ausentes · 🔴
Não adiciona um argumento posicional que falta nem remove posicionais.
**Caminho:** inserir na posição correta, respeitando os opcionais `[...]`.

### L-005 — Nós gerados por `for`, spread e `if` · 🔴
Propriedades editam o molde, valendo para todas as instâncias. Excluir e duplicar são recusados.
**Caminho:** operações sobre o próprio construto (remover o `if`, converter o `for` em itens).

### L-006 — Colar código com membros locais · ⚪
Se o código copiado usa variáveis ou métodos da classe de origem, a validação rejeita a colagem. O
designer não inventa declarações.

### L-007 — Conversão mantém todos os argumentos · 🔴
Ao converter (por exemplo, `Container → AnimatedContainer`), argumentos que o destino não aceita
fazem a validação rejeitar a edição.
**Caminho:** mapear e descartar argumentos incompatíveis, com confirmação.

### L-008 — Multi-seleção limitada · 🔴
Só propriedades de primeiro nível comuns a todos. Eventos e estrutura agem só no primário.
**Caminho:** propriedades aninhadas comuns; excluir, envolver e mover em lote.

### L-009 — Widgets montados por pacotes · ⚪
Só é editável o que está no código-fonte do projeto. Um widget criado dentro de um pacote aparece,
mas a edição vai para o ponto do projeto que o criou.

### L-010 — Extract as Widget · 🟡
Usa o refactoring do Dart Analysis Server, pelo Dart-Code. Sem o Dart-Code não funciona.

## Navegação

### L-011 — Rotas só sintáticas · 🔴
Descobre literais em `routes:` e `GoRoute(path:)`. Rotas montadas dinamicamente e `auto_route` não
aparecem (dá para digitar o caminho).
**Caminho:** avaliar constantes pelo analyzer; receitas por pacote de roteamento.

## Paleta

### L-012 — Previews da paleta · 🔴
São gerados ao iniciar a sessão; widgets novos do projeto pedem "Refresh Palette Previews". Itens sem
tamanho visível (por exemplo, `Expanded(child: SizedBox())`) ficam sem imagem.
**Caminho:** regenerar ao salvar arquivos do projeto; moldura mínima para itens sem tamanho.

### L-013 — Pacotes do pubspec sob demanda · 🟢 30/11/2026 (commit `2ac9732`)
Os widgets de uma dependência só entravam na paleta depois de "Discover" manual.
**Resolvido:** o registro descobre sozinho os widgets de todas as dependências diretas, em todas as
bibliotecas públicas de cada pacote. Um pacote novo no `pubspec` é resolvido e analisado
automaticamente ([ADR 0012](adr/0012-dependency-inference.md)).

## Modo básico (app sem o runtime)

### L-014 — Recursos que exigem o runtime · ⚪
Ficam fora do modo básico: overlay, inserção por clique, arraste, atalhos no app, multi-seleção,
viewport, previews da paleta e inspetor de tema. Use "Start Design Session" para tê-los.

### L-015 — Reload duplo · 🔴
Com o hot-reload-on-save do Dart-Code ativo, uma edição pode gerar dois reloads, porque o modo básico
não recebe o evento de reassemble do app.
**Caminho:** detectar o reload do Dart-Code pelo evento `IsolateReload` antes de disparar outro.

### L-016 — Versões desconhecidas · 🔴
O handshake do modo básico não informa as versões de Flutter e Dart.
**Caminho:** ler `flutterVersion` pelo serviço registrado pelo flutter_tools.

## State management e data binding

### L-017 — Provider só com ChangeNotifier · 🟢 30/11/2026 (commit `2ac9732`)
**Resolvido:** os tipos vêm do que o app registra de fato (`create:`/`value:` de qualquer widget
provedor; registros genéricos de qualquer pacote), sem exigir superclasse.
`context.watch<AuthService>()` aparece para uma classe comum.

### L-018 — Families do Riverpod · 🔴
`provider.family` exige argumento e não é listado.
**Caminho:** pedir o argumento como no caso das ações com parâmetros.

### L-019 — Parâmetros opcionais em ações · 🔴
As ações de método pedem só os parâmetros obrigatórios.
**Caminho:** formulário de argumentos com os opcionais.

### L-020 — Outras abordagens de estado · 🟢 30/11/2026 (commit `2ac9732`)
**Resolvido sem tecnologia codificada:** GetX (`Get.find` + `Obx`), MobX (`Observer`), signals
(`SignalBuilder`), get_it (`GetIt.I.get`), flutter_modular 7 (`inject`, `context.watch` da página),
Riverpod (`ref.watch`/`read`/`invalidate`), Bloc (`state`, `add(Evento())`) e o SDK (`Listenable`,
`Stream`, `Future`). Tudo deduzido pela forma das APIs; testado com os pacotes reais.

### L-021 — Binding restrito · 🟢 30/11/2026 (commit `2ac9732`)
**Resolvido:** acessores `X.of(context)`/`*Of(context)` e extensões de `BuildContext` do projeto, das
dependências e do SDK. Membros de qualquer tipo, até 3 níveis, só por caminhos que levam ao tipo de
destino, com filtros de ruído (ver L-039 e L-041).

### L-022 — Integrações codificadas · 🟢 30/11/2026 (commit `2ac9732`)
**Resolvido:** nenhuma tecnologia está no código. A dedução é genérica
([ADR 0012](adr/0012-dependency-inference.md)). Receitas em `flutter_designer.yaml` (do projeto ou de
um pacote) existem só para corrigir ou acrescentar; o catálogo embutido está vazio.

## Agentes de IA (MCP)

### L-023 — Aquecimento do analyzer · 🔴
A primeira chamada leva cerca de 20 s (o servidor MCP é um segundo processo de analyzer).
**Caminho:** aquecer em segundo plano ao iniciar; ou encaminhar para o motor já aquecido da extensão.

### L-024 — Ferramentas ao vivo só na sessão completa · 🔴
`select_widget` e `screenshot` usam o runtime do designer.
**Caminho:** no modo básico, usar `setSelectionById` e o screenshot do Inspector.

### L-025 — Undo das edições do agente · 🔴
Ficam no undo do editor e no git, não no histórico do designer.
**Caminho:** encaminhar as edições do MCP pela extensão quando ela estiver aberta.

### L-026 — Caminhos absolutos na configuração · 🔴
Os arquivos de configuração gerados contêm caminhos desta máquina e mudam a cada versão da extensão.
**Caminho:** publicar o motor como pacote (`dart pub global activate`) e usar um comando estável.

## Temas, estados, animações, responsividade, acessibilidade

### L-027 — Temas ao vivo · 🔴
Não alterna Material 2/3 nem temas alternativos sem mudar o código. O brilho escuro do viewport só
afeta apps com `darkTheme` e `ThemeMode.system`. O inspetor de tema é somente leitura.
**Caminho:** injetar um `Theme` abaixo do `MaterialApp` pelo runtime; editar o `ThemeData` no código.

### L-028 — Estados de widget · 🔴
Não mostra hover, pressed, focused, disabled ou erro (spec §36, `WidgetState`).
**Caminho:** renderizar variantes no host de preview com `WidgetStatesController`.

### L-029 — Animações explícitas · 🔴
Sem editor para AnimationController, Tween e Hero (spec §63). Widgets implícitos (Animated*) já são
editáveis como qualquer widget.

### L-030 — Breakpoints · 🔴
Além do viewport ao vivo, não manipula LayoutBuilder, MediaQuery ou widgets responsivos (spec §62).

### L-031 — Acessibilidade · 🔴
Semantics, tooltip e labels são editáveis como propriedades comuns. Faltam visualização da árvore
semântica, ordem de foco e verificação de área de toque (spec §57).

## Plugins

### L-032 — Extensão por pacotes · 🟡
Pacotes podem declarar widgets, categorias, templates e design-time data (`flutter_designer.yaml`).
Ainda não podem trazer editores de propriedade, codecs, operações ou ações (spec §84).

## Plataformas, versões e distribuição

### L-033 — Só Windows validado · 🔴
A arquitetura é multiplataforma, mas só o Windows desktop foi validado ponta a ponta.

### L-034 — Flutter mínimo 3.50 · ⚪
Versões anteriores são recusadas pela sessão completa e recebem aviso no modo básico.

### L-035 — Runtime pela extensão · 🔴
Ao habilitar um projeto, a dependência `path:` aponta para a cópia do runtime dentro da extensão, que
muda a cada versão.
**Caminho:** publicar `flutter_designer_runtime` no pub.dev.

### L-036 — Licença · 🟢 30/11/2026 (commit `2ac9732`)
**Resolvido:** BSD-3-Clause ([ADR 0013](adr/0013-official-tools-by-composition.md)), com `LICENSE` na
raiz e nos três pacotes; o VSIX não pula mais a licença.

## Dedução a partir das dependências

### L-037 — Reatividade pela convenção de nome · 🟡
Uma busca chamada `watch`/`listen`/`observe`/`subscribe` é tratada como reativa; as demais, não. Um
pacote fora dessa convenção pode gerar binding que não se atualiza, ou usar a busca errada.
**Hoje:** receita de correção. **Caminho:** confirmar ao vivo (o runtime vê se o widget reconstrói).

### L-038 — Disponibilidade em execução · 🔴
O analyzer garante que o código compila, mas não que o objeto registrado existe acima daquele widget
(Provider fora da subárvore, estado de página do Modular em outra rota, módulo inativo).
**Caminho:** validar com o app rodando (Inspector) e avisar antes de aplicar.

### L-039 — Membros herdados de pacotes ocultos · ⚪
Em classes do projeto e em contêineres reativos, membros herdados de pacotes só aparecem se forem
`value`, `state` ou `data`. Remove o ruído (`isClosed`, `listeners`, `context` do MobX), mas pode
esconder um dado herdado legítimo; nesse caso use expressão (`fx`) ou uma receita.

### L-040 — Tipos genéricos registrados · 🔴
`Provider<List<Item>>` ou `registerSingleton<Cache<User>>()` não viram assunto de busca (o tipo com
argumentos ainda não é escrito como placeholder).

### L-041 — Valores de contexto do SDK limitados · ⚪
Dos acessores do SDK entram só os dados imutáveis, até 2 níveis. Os temas de componente
(`AppBarTheme.of`) ficam de fora, porque `Theme.of(context).appBarTheme` já os alcança. Nunca entram
para texto.

### L-042 — `pub get` automático · 🟡
Depende de `flutterDesigner.autoPubGet` (ligado por padrão), da rede ou do cache, e do lock do
`flutter`. O processo é limitado a 180 s, a saída vai para o log, e os perfis são refeitos com o que
estiver resolvido. Não há aviso visual de falha além do log.

### L-043 — Editor de objeto genérico · ⚪
Exige classe concreta, construtor sem posicionais obrigatórios e `const` ou `@immutable`. Classes de
valor sem essas marcas continuam em expressão (`fx`).

## Integração com ferramentas oficiais

### L-044 — Inspector, Widget Preview e Sidebar fora do designer · 🟡 30/11/2026 (branch `feature/app-context`)
Decidido: composição ([ADR 0013](adr/0013-official-tools-by-composition.md)). Plano e spike:
[plans/official-tools-integration.md](plans/official-tools-integration.md).

**Feito:**
* o Inspector do DevTools embutido no container do designer, com seleção sincronizada nos dois
  sentidos (`InspectorSelectionSync` no runtime, E2E no app real);
* o Sidebar oficial embutido;
* a geração de `@Preview` com variações;
* as propriedades seguindo o cursor.

**Falta:** o Widget Preview dentro do próprio container (hoje abre pelo Dart-Code, L-059).

### L-057 — Incorporação do DevTools sem contrato público · 🔴
`embedMode`, `ide`, `theme` e `dtdUri` foram confirmados no DevTools 2.61, mas podem mudar. Se a
página não carregar, os comandos do Dart-Code (Open DevTools) continuam funcionando. Falta detectar a
falha e cair neles sozinho.

### L-058 — Sidebar depende do Dart-Code · ⚪
A página `editorSidebar` mostra dispositivos e sessões pelos serviços de editor que o Dart-Code
registra no seu DTD (achado com `dart tooling-daemon --list`). Sem o Dart-Code, a view explica e não
mostra nada.

### L-059 — Widget Preview fora do container · 🔴
O designer gera os `@Preview` (claro, escuro, texto 2×, telefone, tablet) e abre o Widget Preview
oficial pelo Dart-Code (`flutter.showWidgetPreview`). Falta:
* hospedar `flutter widget-preview start --machine --web-server` dentro do container. No spike não
  saiu URL em 7 min; a ferramenta oficial também cria `<projeto>/.widget_preview`;
* a variação M2/M3, que exige gerar uma classe `PreviewThemeData`;
* uma galeria própria de componentes.

### L-060 — Propriedades sem app · ⚪
Sem app conectado, o painel e a árvore seguem o cursor (`SourceRuntime`). Não há pixels: sem preview
ao vivo, sem inserir clicando no app, sem viewport. A árvore mostra só o arquivo do cursor. As edições
não recarregam nada.

### L-061 — Webviews embutidas sem teste de renderização · 🔴
Os testes cobrem o servidor DevTools, a URL de incorporação, a página servida sem bloqueio de iframe e
a sincronização da seleção no app real. Falta automatizar a renderização dentro do VS Code (a página
Flutter web dentro da webview).

## Component Designer

### L-045 — Sem "Application Context" · 🟢 30/11/2026 (branch `feature/app-context`)
Era: o host só oferecia Material, Cupertino e Minimal, e as dependências da árvore exigiam
`wrappers:`.

**Como foi resolvido:** ambiente `app` ([ADR 0014](adr/0014-component-designer.md), atualização).
* O host chama o `main()` real do app: inicialização, providers, get_it, Modular, tema, localizações
  e router.
* O runtime (`ApplicationContextHost`) espera o `Navigator` raiz e empurra o componente como página
  por cima.
* O design, a árvore e o hit test ficam focados nessa página.
* Em `auto`, é escolhido quando o componente lê dependências da árvore e nenhum wrapper as fornece.
* Sem Navigator em 30 s: `componentError` com a sugestão de outro ambiente.
* Na IDE: "Retry in App Context" no erro e `Run Component in Environment…`.
* Testes: runtime, motor e E2E no app real (`EmpresaCard` lê `AppInfo`, que só o app fornece).

### L-046 — Tema padrão no host isolado · 🟡
No contexto do app (`app`), o componente usa o tema do próprio app. Nos hosts isolados
(`material`/`cupertino`), `MaterialApp`/`CupertinoApp` ainda usam o tema padrão. Contorno: um wrapper
(`Theme(data: appTheme, child: $child)`) no `flutter_designer.yaml`.

### L-047 — Valores digitados não são salvos · 🔴
Quando falta valor para um parâmetro obrigatório, a extensão pergunta uma expressão Dart e roda.
O valor vale só para aquela execução; para guardar, escreva em `widgets › designTimeData`.

### L-048 — Sem favoritos e sem grafo · 🔴
A busca de componentes mostra os recentes primeiro (§51). Favoritos e o grafo de componentes (§50)
ainda não existem.

### L-049 — Diagnóstico de dependências parcial · 🟡
Reconhece os lookups deduzidos dos pacotes, `X.of(context)` de classes fora do SDK (InheritedWidgets
do projeto, escopos de pacotes) e `dependOnInheritedWidgetOfExactType<T>()`. Isso entrou em
30/11/2026, na branch `feature/app-context`. Ainda olha só a própria classe e o seu `State`: não segue
widgets auxiliares de outros arquivos.

### L-050 — `@Preview` parcial · 🔴
Funções `@Preview` viram cenários do componente que constroem e podem rodar sozinhas; o `wrapper:`
é aplicado. `theme`, `brightness`, `size`, `textScaleFactor` e `localizations` são ignorados, e esses
cenários não aparecem no campo `scenarios` do índice (só no `componentHost`).

### L-051 — Componentes de pacotes locais · 🔴
O índice inclui pacotes locais (path/workspace), mas o host roda dentro do projeto que declara o
componente: um pacote sem `windows/`, `android/`… não executa sozinho.

### L-052 — Três modos, uma sessão de debug · ⚪
▶ Preview, ✎ Design e 🐞 Debug iniciam a mesma sessão de debug do Dart-Code (o designer precisa do
VM service). Mudam o modo inicial (RUN/DESIGN) e se a view de debug vem para frente.

### L-053 — Trocar de componente reinicia · 🔴
Cada componente é um `flutter run` do host gerado. Editar o componente usa hot reload; trocar de
componente ainda inicia outra execução.

### L-054 — §63 sem teste dentro do VS Code · 🔴
O fluxo existe e foi corrigido na v0.2.0: `pub get` → o motor reanalisa → a paleta e o CodeLens se
atualizam. O motor tem teste (`dependency_change_test`). Falta o teste de integração dentro do VS Code
que adicione um pacote visual ao `pubspec`, veja os widgets dele na paleta, remova e veja sumirem.

### L-055 — A tela inicial também roda no contexto do app · ⚪
No ambiente `app` o `main()` real roda inteiro. A tela inicial do app é construída por trás do
componente, com os efeitos dela (chamadas de rede, timers). É o preço de ter o contexto real. Ela não
aparece no design (o foco é a página do componente).

### L-056 — Navegação do app pode cobrir o componente · 🔴
O componente é empurrado assim que existe um Navigator. Um app que navega sozinho depois da partida
(splash → login com `pushReplacement`, redirecionamentos do router) pode trocar a pilha e cobrir ou
remover a página. Sem a página, o design volta ao app inteiro.

## Ambiente (externo ao designer)

### L-E01 — Impeller sem fallback de software · ⚪ externo
Em máquinas sem D3D11 (RDP/VM), o app desktop aborta. **Contorno:** `--no-enable-impeller`; a extensão
detecta e oferece aplicar.

### L-E02 — Corrida C1083 no build Windows · ⚪ externo
Bug do Flutter 3.50 com o `cpp_client_wrapper`. A extensão e os testes tentam de novo
automaticamente; se persistir, `flutter clean`.
