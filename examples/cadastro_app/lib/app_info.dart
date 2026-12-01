import 'package:material_ui/material_ui.dart';

/// Data the app provides to every screen (above its MaterialApp). Components
/// that read it run inside the app's own context (Application Context).
class AppInfo extends InheritedWidget {
  const AppInfo({super.key, required this.empresa, required super.child});

  final String empresa;

  static AppInfo of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppInfo>()!;

  @override
  bool updateShouldNotify(AppInfo oldWidget) => empresa != oldWidget.empresa;
}
