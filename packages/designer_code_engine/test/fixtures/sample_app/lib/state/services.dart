/// Plain classes (no ChangeNotifier, no base class) provided to the app.
class AuthService {
  String get usuario => 'Ana';
  bool get logado => true;

  void sair() {}
}

class Repositorio {
  int get total => 3;

  Future<void> recarregar() async {}
}
