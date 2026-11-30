import 'package:cupertino_ui/cupertino_ui.dart';

/// Cupertino-only component: the host environment is detected (§27).
class IosRow extends StatelessWidget {
  const IosRow({super.key, required this.rotulo});

  final String rotulo;

  @override
  Widget build(BuildContext context) => CupertinoListTile(title: Text(rotulo));
}
