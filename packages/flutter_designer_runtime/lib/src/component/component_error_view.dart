import 'package:flutter/widgets.dart';

/// Shown instead of Flutter's red error box when a component previewed in
/// a Component Session throws while building (§37): what failed and why, in
/// plain words. Uses only the widgets layer, so it works in any host
/// environment (Material, Cupertino, minimal). The IDE receives the same
/// error as an event and offers the actions (stack trace, open source,
/// configure preview, retry).
class ComponentErrorView extends StatelessWidget {
  const ComponentErrorView({super.key, required this.component, required this.details});

  final String component;
  final FlutterErrorDetails details;

  @override
  Widget build(BuildContext context) {
    final String message = details.exceptionAsString().split('\n').where((String l) => l.trim().isNotEmpty).take(8).join('\n');
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: const Color(0xFFFFF3F0),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: DefaultTextStyle(
            style: const TextStyle(color: Color(0xFF5F2120), fontSize: 13, height: 1.3),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('Preview failed: $component', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                const SizedBox(height: 6),
                Text(message),
                const SizedBox(height: 6),
                const Text('Details and actions are in VS Code (Flutter Designer).', style: TextStyle(fontStyle: FontStyle.italic)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
