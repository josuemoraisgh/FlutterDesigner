import 'package:flutter/widgets.dart';
import 'package:flutter_designer_runtime/flutter_designer_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_harness.dart';

class Profile extends StatelessWidget {
  const Profile({super.key});

  @override
  Widget build(BuildContext context) => const Directionality(
    textDirection: TextDirection.ltr,
    child: Column(children: <Widget>[Text('Nome'), Text('Email')]),
  );
}

/// Designer ↔ Flutter Inspector selection (official tools by composition).
void main() {
  late DesignerHarness h;
  late InspectorSelection selection;
  late List<Object?> inspected;
  late InspectorSelectionSync sync;

  setUp(() {
    h = DesignerHarness();
    selection = InspectorSelection();
    inspected = <Object?>[];
    sync = InspectorSelectionSync(controller: h.controller, selection: selection, inspect: inspected.add)..attach();
  });
  tearDown(() => sync.detach());

  Element elementOf(Finder finder) => finder.evaluate().single;

  testWidgets('a designer selection becomes the Inspector selection (and is announced)', (WidgetTester tester) async {
    await h.pump(tester, const Profile());
    final Element nome = elementOf(find.text('Nome'));
    final Element email = elementOf(find.text('Email'));

    // Without an Inspector on screen: mirrored, but nothing announced (debug consoles stay quiet).
    h.controller.select(email, SelectionReason.pointer);
    expect(selection.currentElement, same(h.controller.selected));
    expect(inspected, isEmpty);

    await h.registrar.call(DesignerMethods.setInspectorSync, <String, String>{'announce': 'true'});
    h.controller.select(nome, SelectionReason.pointer);
    expect(selection.currentElement, same(h.controller.selected));
    expect(inspected, <Object?>[h.controller.selected]);

    // Selecting the same node again announces nothing new.
    h.controller.select(nome, SelectionReason.ide);
    expect(inspected, hasLength(1));
  });

  testWidgets('an Inspector selection selects the nearest design node, without echo', (WidgetTester tester) async {
    await h.pump(tester, const Profile());
    // The Inspector may select a framework element deep inside a project widget.
    final Element email = elementOf(find.text('Email'));
    Element? inner;
    email.visitChildElements((Element e) => inner ??= e);
    selection.currentElement = inner ?? email;
    expect(h.controller.selected, isNotNull);
    expect(h.controller.selected!.widget, isA<Text>());
    expect((h.controller.selected!.widget as Text).data, 'Email');
    expect(h.lastSelection(), isNotNull);
    expect(h.events.ofKind(DesignerEvents.selectionChanged).last['reason'], 'inspector');
    expect(inspected, isEmpty, reason: 'no echo back to the Inspector');
    expect(selection.currentElement, same(inner ?? email), reason: "the Inspector keeps its own deeper selection");
  });
}
