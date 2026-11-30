import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_designer_runtime/flutter_designer_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_harness.dart';

class StackApp extends StatelessWidget {
  const StackApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        children: <Widget>[
          SizedBox(width: 800, height: 600),
          Positioned(left: 50, top: 60, child: SizedBox(width: 100, height: 40, child: Text('Card', key: Key('card')))),
        ],
      ),
    );
  }
}

void main() {
  late DesignerHarness h;
  setUp(() => h = DesignerHarness());
  tearDown(() => h.controller.dispose());

  testWidgets('placement into a Stack reports the drop point relative to the Stack', (WidgetTester tester) async {
    await h.pump(tester, const StackApp());
    h.controller.beginPlacement(const PlacementRequest(token: 'sdk:Text', label: 'Text'));
    await tester.pump();
    await tester.tapAt(const Offset(300, 200));
    await tester.pump();
    final Map<String, Object?> target = h.events.ofKind(DesignerEvents.dropRequested).single['target']! as Map<String, Object?>;
    expect((target['parent']! as Map<String, Object?>)['type'], 'Stack');
    expect(target['position'], <String, double>{'x': 300, 'y': 200});
  });

  testWidgets('dragging a Positioned child reports its new left/top', (WidgetTester tester) async {
    await h.pump(tester, const StackApp());
    h.controller.setMode(DesignerMode.design);
    await tester.pump();
    final Offset start = tester.getCenter(find.byKey(const Key('card')));
    final TestGesture gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(40, 0));
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    final Map<String, Object?> move = h.events.ofKind(DesignerEvents.moveRequested).single;
    expect((move['node']! as Map<String, Object?>)['type'], 'Positioned', reason: 'the Stack child holding the grabbed Text');
    expect(move['withinStack'], isTrue);
    final Map<String, Object?> position = (move['target']! as Map<String, Object?>)['position']! as Map<String, Object?>;
    expect(position['x'], 90);
    expect(position['y'], 90);
  });

  testWidgets('screenshot captures the selected widget without the overlay', (WidgetTester tester) async {
    await h.pump(tester, const StackApp());
    h.controller.setMode(DesignerMode.design);
    final Element card = tester.element(find.byKey(const Key('card')));
    h.controller.select(card, SelectionReason.ide);
    await tester.pump();
    final Map<String, Object?>? shot = await tester.runAsync<Map<String, Object?>?>(() => h.controller.screenshot(card, maxSize: 200));
    expect(shot, isNotNull);
    final List<int> png = base64Decode(shot!['png']! as String);
    expect(png.sublist(1, 4), utf8.encode('PNG'));
    expect(shot['width'], greaterThan(0));
  });

  testWidgets('palette previews render offscreen with the app context', (WidgetTester tester) async {
    final DesignerHarness ph = DesignerHarness(
      previews: PreviewRegistry(<String, Widget Function()>{
        'sdk:Text': () => const Text('Preview me'),
      }),
    );
    addTearDown(ph.controller.dispose);
    await ph.pump(tester, const StackApp());
    expect(ph.controller.mountPreview('sdk:Text'), isTrue);
    await tester.pump();
    expect(find.text('Preview me'), findsOneWidget, reason: 'mounted in the offscreen host');
    final Map<String, Object?>? shot = await tester.runAsync<Map<String, Object?>?>(() => ph.controller.capturePreview(maxSize: 120));
    expect(shot, isNotNull);
    expect(base64Decode(shot!['png']! as String).sublist(1, 4), utf8.encode('PNG'));
    ph.controller.unmountPreview();
    await tester.pump();
    expect(find.text('Preview me'), findsNothing, reason: 'unmounted after capture');
    expect(ph.controller.mountPreview('unknown'), isFalse);
  });
}
