import 'package:material_ui/material_ui.dart';

import '../app_info.dart';

/// Reads what the app provides (AppInfo): ▶ Preview runs it inside the
/// app's own context, with the app's theme and dependencies.
class EmpresaCard extends StatelessWidget {
  const EmpresaCard({super.key});

  @override
  Widget build(BuildContext context) {
    final AppInfo info = AppInfo.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text('Empresa'),
            Text(info.empresa),
          ],
        ),
      ),
    );
  }
}
