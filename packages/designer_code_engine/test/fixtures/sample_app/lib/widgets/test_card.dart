import 'package:material_ui/material_ui.dart';

/// The component of the Component Runner acceptance criterion (§62).
class TestCard extends StatelessWidget {
  const TestCard({super.key});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Text('Teste'),
      ),
    );
  }
}
