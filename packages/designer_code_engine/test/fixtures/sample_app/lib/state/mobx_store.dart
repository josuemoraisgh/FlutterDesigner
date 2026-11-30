import 'package:mobx/mobx.dart';

/// A MobX store written without code generation.
class CarrinhoStore with Store {
  final Observable<int> itens = Observable<int>(0);

  void adicionar() => runInAction(() => itens.value++);
}
