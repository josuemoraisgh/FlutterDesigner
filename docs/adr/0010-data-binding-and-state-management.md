# ADR 0010 — Data binding e state management sem anotações

**Status:** aceito; a parte de adaptadores por tecnologia foi substituída pelo [ADR 0012](0012-dependency-inference.md)

## Contexto
O §20 pede alternar uma propriedade entre literal, expressão e *binding*. O §31/§32 pede ações de
evento para setState, Provider, Bloc e Riverpod, e uma arquitetura aberta para outras abordagens
(GetX, MobX…). O §68 proíbe um low-code fechado: a saída tem de ser o Dart que um desenvolvedor
escreveria. E o usuário não deve precisar marcar o código.

## Decisão
* **Escopo pelo analyzer.** O `BindingScope` calcula, a partir da AST resolvida, o que o código pode
  referenciar na posição do widget:
  * locais e parâmetros, inclusive variáveis de builder e de `for`;
  * membros da classe e `widget.*` de um `State`;
  * declarações top-level;
  * as "alças" de state management (`BuildContext`, `WidgetRef`).
* **Fontes e ações por adaptador.** Interfaces segregadas:
  * `BindingSourceProvider`: de onde vêm os valores;
  * `EventActionProvider`: quais chamadas mudam o estado.

  O `StateManagementAdapter` implementa as duas e é escolhido pelas dependências do `pubspec`. Os
  adaptadores existentes:

  | Adaptador | Binding | Ações |
  |---|---|---|
  | setState | campos do `State` (rebuild no setState) | toggle / incremento / atribuição |
  | ValueNotifier | `ValueListenableBuilder` envolvendo o widget | `.value = …` |
  | provider | `context.watch<T>()` dos `ChangeNotifier` do projeto | `context.read<T>().método()` |
  | flutter_bloc | `context.watch<C>().state` | métodos de Cubit, `bloc.add(Evento())` |
  | Riverpod | `ref.watch(provider)` | `ref.read(p.notifier).método()`, `ref.invalidate(p)` |

  Uma nova abordagem é só um novo adaptador; os demais não mudam.
* **Descoberta sem anotações.** Os adaptadores procuram no `lib/` do projeto, pelo modelo de
  elementos (na mesma sessão do analyzer da edição), subclasses de `ChangeNotifier`/`BlocBase` e
  variáveis top-level do tipo `ProviderListenable`. As classes de pacotes são reconhecidas por pacote e
  nome (`ClassRef.inPackage`/`movable`), porque riverpod, bloc e até o Flutter 3.50 (`package:listen`)
  mudam a organização interna entre versões.
* **Casamento de tipos.** Membros são expandidos até 2 níveis (`cliente.endereco.cidade`; `length` de
  coleções; `value` de `AsyncValue`). Cada valor é adaptado ao tipo do parâmetro do jeito idiomático,
  ou descartado:
  * atribuível como está;
  * `x ?? ''` para um valor anulável;
  * `'$x'` para texto;
  * `x.toDouble()` para `int` → `double`.
* **Ids re-resolvidos.** A IDE recebe candidatos e ações com um `id` e os devolve por id. O motor
  recalcula a lista na posição atual; um id que não vale mais ali é recusado (`unknownBinding`,
  `unknownAction`). Os argumentos digitados pelo usuário são validados como expressões Dart, e a
  transação de sempre (validação, reparo de `const`, undo) se aplica.
* As ações de evento passaram de um `switch` fechado para `EventActionBuilder`s registrados
  (navegação, SnackBar, diálogo, pop, rotas, go_router, state).

## Consequências
* Qualquer projeto funciona sem marcações; o código gerado é o dos guias oficiais de cada pacote.
* Não suportado ainda:
  * `Provider<T>` de classes que não são `ChangeNotifier`;
  * *families* do Riverpod;
  * métodos com parâmetros opcionais (só os obrigatórios são pedidos);
  * GetX e MobX (cabem como novos adaptadores).
* Validado por `test/binding_test.dart` (20 testes, com provider, flutter_bloc e flutter_riverpod
  reais no projeto de teste) e por um passo do E2E que liga `Text('$salvos')`, gera
  `setState(() => salvos++)` e vê o app real atualizar.
