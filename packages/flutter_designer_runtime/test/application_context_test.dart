import 'package:flutter/widgets.dart';
import 'package:flutter_designer_runtime/flutter_designer_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_harness.dart';

/// Something the APP provides above its Navigator (any technology would do).
class Company extends InheritedWidget {
  const Company({super.key, required this.name, required super.child});

  final String name;

  static Company of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<Company>()!;

  @override
  bool updateShouldNotify(Company oldWidget) => name != oldWidget.name;
}

class CompanyBadge extends StatelessWidget {
  const CompanyBadge({super.key});

  @override
  Widget build(BuildContext context) => Text('Empresa ${Company.of(context).name}');
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) => const Text('Home of the app');
}

/// The app as its own main() builds it: a provider above a Navigator.
Widget app() => Company(
  name: 'ACME',
  child: WidgetsApp(
    color: const Color(0xFF000000),
    pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) => PageRouteBuilder<T>(
      settings: settings,
      pageBuilder: (BuildContext context, _, _) => builder(context),
    ),
    home: const HomeScreen(),
  ),
);

/// Application Context (§28): the component runs inside the app's context.
void main() {
  testWidgets('the component is pushed over the app root Navigator and sees what the app provides', (WidgetTester tester) async {
    final DesignerHarness h = DesignerHarness();
    await h.pump(tester, app());
    final ApplicationContextHost host = ApplicationContextHost(component: 'CompanyBadge', page: () => const CompanyBadge(), controller: h.controller);
    host.start();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    expect(host.shown, isTrue);
    expect(find.text('Empresa ACME'), findsOneWidget, reason: 'the app-provided value is visible to the component');
    expect(h.controller.appRoot, same(host.pageElement), reason: 'design is focused on the component page');

    final List<String> types = <String>[];
    void collect(Map<String, Object?> node) {
      types.add(node['type']! as String);
      for (final Object? c in node['children']! as List<Object?>) {
        collect(c! as Map<String, Object?>);
      }
    }

    for (final Object? root in (await h.registrar.call(DesignerMethods.getTree))['roots']! as List<Object?>) {
      collect(root! as Map<String, Object?>);
    }
    expect(types, contains('CompanyBadge'));
    expect(types, isNot(contains('HomeScreen')), reason: "the app's own screens are not design nodes");

    // Leaving the page gives the whole app back to the designer.
    ApplicationContextHost.rootNavigator(tester.binding.rootElement)!.pop();
    await tester.pump();
    await tester.pump();
    expect(h.controller.appRoot, isNot(same(host.pageElement)));
    expect(find.text('Home of the app'), findsOneWidget);
    host.stop();
  });

  testWidgets('an app that never builds a Navigator is reported, not hung', (WidgetTester tester) async {
    final DesignerHarness h = DesignerHarness();
    await h.pump(tester, const Directionality(textDirection: TextDirection.ltr, child: Text('no navigator')));
    final ApplicationContextHost host = ApplicationContextHost(
      component: 'CompanyBadge',
      page: () => const CompanyBadge(),
      controller: h.controller,
      timeout: const Duration(milliseconds: 300),
    );
    host.start();
    await tester.pump(const Duration(milliseconds: 500));
    expect(host.shown, isFalse);
    final Map<String, Object?> error = h.events.ofKind(DesignerEvents.componentError).single;
    expect(error['component'], 'CompanyBadge');
    expect(error['message'], contains('did not build a Navigator'));
  });
}
