import 'package:flutter/foundation.dart';

/// Page-scoped view model (flutter_modular 7 `provide:`).
class LojaViewModel extends ChangeNotifier {
  int itens = 0;

  void adicionar() {
    itens++;
    notifyListeners();
  }
}
