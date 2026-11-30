import 'package:material_ui/material_ui.dart';

class CadastroClienteScreen extends StatefulWidget {
  const CadastroClienteScreen({super.key});

  @override
  State<CadastroClienteScreen> createState() => _CadastroClienteScreenState();
}

class _CadastroClienteScreenState extends State<CadastroClienteScreen> {
  final TextEditingController nomeController = TextEditingController();
  int salvos = 0;

  void salvarCliente() {
    setState(() => salvos++);
  }

  @override
  void dispose() {
    nomeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Clientes')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: nomeController,
              decoration: const InputDecoration(labelText: 'Nome'),
            ),
            const SizedBox(height: 12),
            const TextField(decoration: InputDecoration(labelText: 'E-mail')),
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => nomeController.clear(),
                  child: const Text('Limpar'),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: salvarCliente,
                  child: const Text('Salvar'),
                ),
              ],
            ),
            const SizedBox(height: 24),
            Text('Clientes salvos: $salvos'),
          ],
        ),
      ),
    );
  }
}
