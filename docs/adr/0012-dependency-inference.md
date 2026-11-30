# ADR 0012 — Dedução automática a partir das dependências (sem tecnologia codificada)

**Status:** aceito. Substitui a parte de "adaptadores por tecnologia" do ADR 0010.

## Contexto
O ADR 0010 trazia adaptadores escritos para provider, flutter_bloc e Riverpod, e depois receitas YAML
por tecnologia. As duas formas amarram o designer a uma lista de pacotes. O objetivo agora é outro:
**qualquer pacote colocado no `pubspec` deve ser entendido e usado sem ajuste do usuário.**

## Decisão
O designer deduz tudo pelo analyzer, pela **forma** das APIs. Nenhum nome de pacote fica no código.

### Fluxo automático
1. O `pubspec.yaml` muda (o usuário ou um agente edita). A extensão (`DependencyService`) roda
   `flutter pub get` se o `package_config` estiver desatualizado. Antes, espera alguns segundos, para o
   Dart-Code fazer isso primeiro se quiser.
2. O motor recria os contextos do analyzer (`AnalysisWorkspace.packagesChanged`), porque o
   `package_config` só é lido na criação, e reconstrói os serviços do projeto.
3. Cada dependência é analisada:
   * widgets entram na paleta (todas as bibliotecas públicas do pacote, sem "Discover" manual);
   * classes de valor ganham editor de objeto;
   * as APIs de estado, os observadores e os valores de `BuildContext` são deduzidos (ver abaixo).
4. O resultado vira um **perfil por pacote**: a view "Dependencies", o log, o comando `packages` do
   motor e a ferramenta `project` do MCP. Pacotes novos ou atualizados geram um aviso ao usuário.

### Regras de dedução

| O que | Como é reconhecido |
|---|---|
| Tipos registrados pelo app | Widgets genéricos de pacote com `create:`/`value:` (`Provider<T>`, `BlocProvider`); métodos genéricos que recebem `T`, uma fábrica de `T` ou uma `Function` (`registerSingleton<T>`, `Get.put`, `c.add(Repo.new)` → o retorno da fábrica). O argumento de tipo só conta se foi escrito ou é deduzível; senão é só o limite (`T extends ChangeNotifier`). |
| Buscas "me dá um `T`" | `T m<T>()` em extensão de `BuildContext`, função global, método estático ou singleton (variável global ou getter estático da própria classe), incluindo extensões aplicáveis a ele. Exclui o que recebe parâmetros do tipo `T` (é seletor, como `responsiveValue`). |
| Buscas por chave | Métodos de uma alça em escopo: `T m<T>(K<T> chave)` e `void m(K chave)`, como `ref.watch(p)` e `ref.invalidate(p)`. `K` precisa ser um tipo do próprio pacote, nunca `Object` nem do SDK. |
| Pareamento registro ↔ busca | Primeiro, APIs declaradas na **mesma biblioteca** (`Scoped.add` ↔ `context.watch` do Modular 7; `ModularContext.add` ↔ `inject`). Depois, pacotes relacionados pelo grafo de dependências (`flutter_bloc` → `provider`). |
| Reativo ou não | Pelo nome da busca (`watch`/`listen`/`observe`/`subscribe`), convenção do ecossistema. Binding usa a busca reativa; ações, a não reativa (`read`, `get`, `find`). |
| O que reconstrói a tela | Um widget observador de um pacote: único parâmetro obrigatório `Widget Function([BuildContext])`, num pacote que depende do pacote do valor (`Observer`, `Obx`, `SignalBuilder`). Senão, os builders do SDK: `ListenableBuilder`, `StreamBuilder`, `FutureBuilder`. |
| Valores de `BuildContext` | `X.of(context)`/`*Of(context)` e getters de extensões de `BuildContext`. Fora do projeto, só dados (`@immutable`, `dart:ui`, primitivos). Os do SDK nunca entram para texto, e os temas de componente ficam de fora (`Theme.of(context).appBarTheme` já os alcança). |
| Ações | Métodos declarados pelo projeto. Métodos de pacote que recebem tipos do projeto, com uma ação por subtipo concreto quando o parâmetro é abstrato ou selado (`bloc.add(Evento())`). `value` atribuível. Callbacks. Comandos do SDK declarados na própria classe, fora das convenções de callback (`did…`, `handle…`, `markNeeds…`…). |
| Ruído excluído | Membros `@protected`, `@visibleForTesting`, `@internal`, depreciados ou `debug…`. Sobrescritas de membros protegidos. Em classes do projeto e em contêineres reativos, membros herdados de pacotes só se forem o valor guardado (`value`, `state`, `data`). |

### Receitas
Continuam existindo, mas **só como correção opcional** (`flutter_designer.yaml` do projeto ou de um
pacote: acrescentar, sobrescrever por `id`, `enabled: false`, condição de versão). O catálogo
embutido está vazio.

## Consequências
* Validado com provider, flutter_bloc, flutter_riverpod 3, get, get_it, mobx/flutter_mobx, signals e
  flutter_modular 7 reais no projeto de teste, sem nenhuma receita para eles. São 111 testes do motor,
  inclusive testes do que **não** pode aparecer.
* No VS Code real, adicionar um pacote ao `pubspec` produz o perfil sozinho (teste de integração).
* As heurísticas (nomes reativos, pareamento, filtros de ruído) podem errar num pacote fora das
  convenções; para isso existem as receitas de correção. Ver o registro de limitações (L-037 a L-042).
