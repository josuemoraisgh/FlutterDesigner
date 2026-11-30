/// The project's own state convention (no package): taught to the designer
/// by a recipe in flutter_designer.yaml.
class AppStore {
  AppStore._();

  static final AppStore instance = AppStore._();

  String get titulo => 'Loja';

  void limpar() {}
}
