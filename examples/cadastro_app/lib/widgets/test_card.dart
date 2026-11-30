import 'package:material_ui/material_ui.dart';

/// A component designed on its own (Component Session): ▶ Preview / ✎ Design
/// above the class run it without the rest of the app.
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
