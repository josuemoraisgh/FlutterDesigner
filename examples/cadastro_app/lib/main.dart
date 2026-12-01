import 'package:material_ui/material_ui.dart';

import 'app_info.dart';
import 'screens/cadastro_cliente.dart';

void main() => runApp(const CadastroApp());

class CadastroApp extends StatelessWidget {
  const CadastroApp({super.key});

  @override
  Widget build(BuildContext context) {
    return AppInfo(
      empresa: 'ACME Cadastros',
      child: MaterialApp(
        title: 'Cadastro',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(colorSchemeSeed: Colors.indigo),
        home: const CadastroClienteScreen(),
      ),
    );
  }
}
