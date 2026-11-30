import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_designer_runtime/flutter_designer_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_harness.dart';

class ResponsiveApp extends StatefulWidget {
  const ResponsiveApp({super.key});

  @override
  State<ResponsiveApp> createState() => ResponsiveAppState();
}

class ResponsiveAppState extends State<ResponsiveApp> {
  int taps = 0;

  @override
  Widget build(BuildContext context) {
    final MediaQueryData mq = MediaQuery.of(context);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        children: <Widget>[
          Text('${mq.size.width.round()}x${mq.size.height.round()} ${mq.platformBrightness.name}', key: const Key('size')),
          Text(mq.size.width < 600 ? 'phone' : 'wide', key: const Key('layout')),
          GestureDetector(
            onTap: () => setState(() => taps++),
            child: SizedBox(width: 120, height: 40, child: Text('taps $taps', key: const Key('button'))),
          ),
        ],
      ),
    );
  }
}

void main() {
  late DesignerHarness h;
  setUp(() => h = DesignerHarness());
  tearDown(() => h.controller.dispose());

  testWidgets('viewport emulation changes MediaQuery live and keeps app state', (WidgetTester tester) async {
    await h.pump(tester, const ResponsiveApp());
    await tester.tap(find.byKey(const Key('button')));
    await tester.pump();
    expect(find.text('taps 1'), findsOneWidget);
    expect(find.text('wide'), findsOneWidget);

    h.controller.setViewport(const ViewportConfig(size: Size(360, 800), brightness: Brightness.dark));
    await tester.pump();
    expect(find.text('360x800 dark'), findsOneWidget);
    expect(find.text('phone'), findsOneWidget, reason: 'responsive layout reacts');
    expect(find.text('taps 1'), findsOneWidget, reason: 'state preserved across reparenting');

    // RUN-mode taps still reach the app through the scaled frame.
    await tester.tap(find.byKey(const Key('button')));
    await tester.pump();
    expect(find.text('taps 2'), findsOneWidget);

    h.controller.setViewport(null);
    await tester.pump();
    expect(find.text('wide'), findsOneWidget);
    expect(find.text('taps 2'), findsOneWidget);
  });

  testWidgets('selection and hit testing follow the scaled viewport', (WidgetTester tester) async {
    await h.pump(tester, const ResponsiveApp());
    h.controller.setViewport(const ViewportConfig(size: Size(1600, 1200)));
    h.controller.setMode(DesignerMode.design);
    await tester.pump();
    final Rect button = tester.getRect(find.byKey(const Key('button')));
    await tester.tapAt(button.center);
    await tester.pump();
    expect(h.lastSelection()!['type'], 'Text');
    expect(find.text('taps 0'), findsOneWidget, reason: 'design mode still blocks the app');
  });

  testWidgets('shift-click builds a multi-selection', (WidgetTester tester) async {
    await h.pump(tester, const ResponsiveApp());
    h.controller.setMode(DesignerMode.design);
    await tester.pump();
    await tester.tapAt(tester.getCenter(find.byKey(const Key('size'))));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tapAt(tester.getCenter(find.byKey(const Key('layout'))), kind: PointerDeviceKind.mouse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();

    final Map<String, Object?> event = h.events.ofKind(DesignerEvents.selectionChanged).last;
    expect((event['node']! as Map<String, Object?>)['label'], startsWith('"'));
    final List<Object?> additional = event['additional']! as List<Object?>;
    expect(additional, hasLength(1));
    expect(h.controller.additionalSelection, hasLength(1));

    // A plain click resets to a single selection.
    await tester.tapAt(tester.getCenter(find.byKey(const Key('button'))));
    await tester.pump();
    expect(h.controller.additionalSelection, isEmpty);
  });
}
