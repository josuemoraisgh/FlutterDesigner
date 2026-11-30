import 'package:flutter_modular/flutter_modular.dart';
import 'package:material_ui/material_ui.dart';

import 'state/loja_view_model.dart';

/// A global bind (read with `inject<T>()`), distinct from page state.
class Catalogo {
  String get nome => 'Catálogo';

  void sincronizar() {}
}

final Module appModule = createModule(
  register: (ModularContext c) {
    c.addSingleton(Catalogo.new);
    c.route(
      '/loja',
      child: (BuildContext context, RouteState state) => const Placeholder(),
      provide: (Scoped s) => s.addChangeNotifier(LojaViewModel.new),
    );
  },
);
