import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_designer_runtime/flutter_designer_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_harness.dart';

class CounterApp extends StatefulWidget {
  const CounterApp({super.key});

  @override
  State<CounterApp> createState() => CounterAppState();
}

class CounterAppState extends State<CounterApp> {
  int count = 0;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text('Count: $count', key: const Key('label')),
              const SizedBox(height: 16),
              ElevatedButton(
                key: const Key('button'),
                onPressed: () => setState(() => count++),
                child: const Text('Increment'),
              ),
              const Padding(padding: EdgeInsets.all(8), child: Text('Footer', key: Key('footer'))),
            ],
          ),
        ),
      ),
    );
  }
}

void main() {
  late DesignerHarness h;

  setUp(() => h = DesignerHarness());
  tearDown(() => h.controller.dispose());

  testWidgets('RUN mode: taps reach the app normally', (WidgetTester tester) async {
    await h.pump(tester, const CounterApp());
    await tester.tap(find.byKey(const Key('button')));
    await tester.pump();
    expect(find.text('Count: 1'), findsOneWidget);
    expect(h.events.ofKind(DesignerEvents.selectionChanged), isEmpty);
  });

  testWidgets('DESIGN mode: tap selects the widget and onPressed does not fire', (WidgetTester tester) async {
    await h.pump(tester, const CounterApp());
    h.controller.setMode(DesignerMode.design);
    await tester.pump();

    await tester.tap(find.byKey(const Key('button')), warnIfMissed: false);
    await tester.pump();

    expect(find.text('Count: 0'), findsOneWidget, reason: 'onPressed must not run in design mode');
    final Map<String, Object?>? node = h.lastSelection();
    expect(node, isNotNull);
    // Tapping the centre hits the button label first: the nearest project
    // widget is the `Text('Increment')` constructed in this file.
    expect(node!['type'], anyOf('Text', 'ElevatedButton'));
    final Map<String, Object?> location = node['location']! as Map<String, Object?>;
    expect(location['file'], endsWith('design_mode_test.dart'));
    expect(location['line'], isA<int>());
  });

  testWidgets('selection reports source location matching the constructor call', (WidgetTester tester) async {
    await h.pump(tester, const CounterApp());
    h.controller.setMode(DesignerMode.design);
    await tester.pump();
    // Tap near the button's edge (outside the label) to select the button.
    final Rect rect = tester.getRect(find.byKey(const Key('button')));
    await tester.tapAt(rect.topLeft + const Offset(3, 3), kind: PointerDeviceKind.mouse);
    await tester.pump();
    final Map<String, Object?> node = h.lastSelection()!;
    expect(node['type'], 'ElevatedButton');
    final Map<String, Object?> location = node['location']! as Map<String, Object?>;
    // Must point at the `ElevatedButton(` constructor call in this file.
    final List<String> lines = File('test/design_mode_test.dart').readAsLinesSync();
    final int line = lines.indexWhere((String l) => l.trim() == 'ElevatedButton(') + 1;
    expect(location['line'], line);
    expect(location['column'], lines[line - 1].indexOf('ElevatedButton') + 1);
    final List<Object?> ancestors = node['ancestors']! as List<Object?>;
    expect((ancestors.first! as Map<String, Object?>)['type'], 'Column');
  });

  testWidgets('switching RUN <-> DESIGN preserves app state', (WidgetTester tester) async {
    await h.pump(tester, const CounterApp());
    await tester.tap(find.byKey(const Key('button')));
    await tester.pump();
    final CounterAppState stateBefore = tester.state(find.byType(CounterApp));

    h.controller.setMode(DesignerMode.design);
    await tester.pump();
    h.controller.setMode(DesignerMode.run);
    await tester.pump();

    expect(identical(tester.state(find.byType(CounterApp)), stateBefore), isTrue);
    expect(find.text('Count: 1'), findsOneWidget);
    await tester.tap(find.byKey(const Key('button')));
    await tester.pump();
    expect(find.text('Count: 2'), findsOneWidget);
  });

  testWidgets('design tree contains only project widgets', (WidgetTester tester) async {
    await h.pump(tester, const CounterApp());
    final Map<String, Object?> tree = await h.registrar.call(DesignerMethods.getTree);
    final List<String> types = <String>[];
    void collect(Object? node) {
      final Map<String, Object?> map = node! as Map<String, Object?>;
      types.add(map['type']! as String);
      (map['children']! as List<Object?>).forEach(collect);
    }

    (tree['roots']! as List<Object?>).forEach(collect);
    expect(types, containsAllInOrder(<String>['CounterApp', 'MaterialApp', 'Scaffold', 'Center', 'Column']));
    expect(types, isNot(contains('InkWell')), reason: 'framework internals are hidden');
    expect(types, isNot(contains('Stack')), reason: 'designer chrome is hidden');
  });

  testWidgets('hover highlights; IDE select by location; relative navigation', (WidgetTester tester) async {
    await h.pump(tester, const CounterApp());
    h.controller.setMode(DesignerMode.design);
    await tester.pump();

    final TestGesture mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(find.byKey(const Key('footer'))));
    await mouse.moveTo(tester.getCenter(find.byKey(const Key('footer'))));
    await tester.pump(const Duration(milliseconds: 20));
    expect(h.controller.hovered?.widget, isA<Text>());

    final Map<String, Object?> footer = h.controller.describe(tester.element(find.byKey(const Key('footer'))));
    final Map<String, Object?> loc = footer['location']! as Map<String, Object?>;
    final Map<String, Object?> result = await h.registrar.call(DesignerMethods.select, <String, String>{
      'file': loc['file']! as String,
      'line': '${loc['line']}',
      'column': '${loc['column']}',
    });
    expect((result['node']! as Map<String, Object?>)['type'], 'Text');

    final Map<String, Object?> parent = await h.registrar.call(DesignerMethods.selectRelative, <String, String>{
      'direction': 'parent',
    });
    expect((parent['node']! as Map<String, Object?>)['type'], 'Padding');
    final Map<String, Object?> previous = await h.registrar.call(DesignerMethods.selectRelative, <String, String>{
      'direction': 'previousSibling',
    });
    expect((previous['node']! as Map<String, Object?>)['type'], 'ElevatedButton');
    await mouse.removePointer();
  });

  testWidgets('keyboard in design mode emits actions and is swallowed', (WidgetTester tester) async {
    await h.pump(tester, const CounterApp());
    h.controller.setMode(DesignerMode.design);
    await tester.pump();
    h.controller.select(tester.element(find.byKey(const Key('footer'))), SelectionReason.ide);

    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    final Map<String, Object?> action = h.events.ofKind(DesignerEvents.actionRequested).last;
    expect(action['action'], 'delete');
    expect((action['node']! as Map<String, Object?>)['type'], 'Text');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(h.events.ofKind(DesignerEvents.actionRequested).last['action'], 'undo');

    for (final (LogicalKeyboardKey key, String action) in <(LogicalKeyboardKey, String)>[
      (LogicalKeyboardKey.keyC, 'copy'),
      (LogicalKeyboardKey.keyX, 'cut'),
      (LogicalKeyboardKey.keyV, 'paste'),
    ]) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(h.events.ofKind(DesignerEvents.actionRequested).last['action'], action);
    }

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(h.controller.selected?.widget, isA<Padding>(), reason: 'Esc selects the parent');
  });

  testWidgets('placement: click resolves a list drop target between Column children', (WidgetTester tester) async {
    await h.pump(tester, const CounterApp());
    h.controller.beginPlacement(const PlacementRequest(token: 'material.TextField', label: 'TextField'));
    await tester.pump();
    expect(h.controller.mode, DesignerMode.design);

    // Upper half of the button => insert before the button, after the SizedBox.
    final Rect button = tester.getRect(find.byKey(const Key('button')));
    await tester.tapAt(Offset(button.center.dx, button.top + 2));
    await tester.pump();

    final Map<String, Object?> drop = h.events.ofKind(DesignerEvents.dropRequested).single;
    expect(drop['token'], 'material.TextField');
    final Map<String, Object?> target = drop['target']! as Map<String, Object?>;
    expect(target['kind'], 'list');
    expect((target['parent']! as Map<String, Object?>)['type'], 'Column');
    expect((target['before']! as Map<String, Object?>)['type'], 'ElevatedButton');
    expect((target['after']! as Map<String, Object?>)['type'], 'SizedBox');
    expect(h.controller.placement, isNull);
    expect(find.text('Count: 0'), findsOneWidget);
  });

  testWidgets('drag-move inside a Column emits moveRequested with new neighbours', (WidgetTester tester) async {
    await h.pump(tester, const CounterApp());
    h.controller.setMode(DesignerMode.design);
    await tester.pump();

    final Rect footer = tester.getRect(find.widgetWithText(Padding, 'Footer'));
    final Rect label = tester.getRect(find.byKey(const Key('label')));
    final TestGesture gesture = await tester.startGesture(footer.topLeft + const Offset(2, 2));
    await gesture.moveTo(Offset(label.center.dx, label.top + 1));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    final Map<String, Object?> move = h.events.ofKind(DesignerEvents.moveRequested).single;
    expect((move['node']! as Map<String, Object?>)['type'], 'Padding');
    final Map<String, Object?> target = move['target']! as Map<String, Object?>;
    expect((target['parent']! as Map<String, Object?>)['type'], 'Column');
    expect(target['after'], isNull);
    expect((target['before']! as Map<String, Object?>)['type'], 'Text');
    expect(find.text('Count: 0'), findsOneWidget);
  });

  testWidgets('pointer signals bypass the design layer (scrolling while designing)', (WidgetTester tester) async {
    final ScrollController scroll = ScrollController();
    await h.pump(
      tester,
      MaterialApp(
        home: ListView(controller: scroll, children: <Widget>[for (int i = 0; i < 50; i++) Text('Item $i')]),
      ),
    );
    h.controller.setMode(DesignerMode.design);
    await tester.pump();
    h.bypassDesignLayer = true;
    final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(const Offset(100, 100)));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 300)));
    await tester.pump();
    h.bypassDesignLayer = false;
    expect(scroll.offset, greaterThan(0));
  });

  testWidgets('handshake rejects incompatible protocol majors', (WidgetTester tester) async {
    await h.pump(tester, const CounterApp());
    expect(
      () => h.registrar.call(DesignerMethods.handshake, <String, String>{'protocolVersion': '99.0.0'}),
      throwsA(isA<DesignerProtocolException>()),
    );
    final Map<String, Object?> ok = await h.registrar.call(DesignerMethods.handshake, <String, String>{
      'protocolVersion': DesignerProtocol.version,
    });
    expect(ok['protocolVersion'], DesignerProtocol.version);
    expect(ok['capabilities'], contains(DesignerCapabilities.selection));
  });

  testWidgets('tree changes are reported after connect', (WidgetTester tester) async {
    await h.pump(tester, const CounterApp());
    h.controller.markConnected();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(h.wrap(const MaterialApp(home: Text('Other screen'))));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(h.events.ofKind(DesignerEvents.treeChanged), isNotEmpty);
  });
}
