import 'package:material_ui/material_ui.dart';

/// Stand-in for go_router's GoRoute (route discovery is syntactic).
class GoRoute {
  const GoRoute({required this.path, this.name});
  final String path;
  final String? name;
}

const List<GoRoute> goRoutes = <GoRoute>[GoRoute(path: '/detalhes', name: 'detalhes')];

Widget buildApp() => MaterialApp(
  routes: <String, WidgetBuilder>{
    '/clientes': (context) => const SizedBox(),
    '/pedidos': (context) => const SizedBox(),
  },
);
