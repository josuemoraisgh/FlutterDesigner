import 'package:flutter/widgets.dart';
import 'package:flutter_designer_runtime/flutter_designer_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_harness.dart';

class Exploding extends StatelessWidget {
  const Exploding({super.key});

  @override
  Widget build(BuildContext context) => throw StateError('CartModel not found above Exploding');
}

/// Component Session (§10, §36, §37): the session kind is reported to the
/// IDE, build errors become a readable panel, and are sent as events.
void main() {
  test('the IDE sees which kind of session is running', () async {
    final DesignerHarness h = DesignerHarness();
    final Map<String, Object?> app = await h.registrar.call(DesignerMethods.getState);
    expect(app['session'], <String, Object?>{'kind': 'application'});

    h.controller.component = 'TestCard';
    final Map<String, Object?> component = await h.registrar.call(DesignerMethods.getState);
    expect(component['session'], <String, Object?>{'kind': 'component', 'component': 'TestCard', 'context': 'isolated'});
    h.controller.applicationContext = true;
    expect((await h.registrar.call(DesignerMethods.getState))['session'], containsPair('context', 'application'));
  });

  test('errors are reported with the component, message and a trimmed stack', () {
    final RecordingEventSink events = RecordingEventSink();
    final ComponentSession session = ComponentSession(component: 'TestCard', events: events);
    session.report(FlutterErrorDetails(
      exception: StateError('boom'),
      library: 'widgets library',
      stack: StackTrace.fromString(List<String>.generate(100, (int i) => '#$i frame').join('\n')),
    ));
    final Map<String, Object?> event = events.ofKind(DesignerEvents.componentError).single;
    expect(event['component'], 'TestCard');
    expect(event['message'], 'Bad state: boom');
    expect(event['library'], 'widgets library');
    expect((event['stack']! as String).split('\n'), hasLength(ComponentSession.stackLines));
  });

  testWidgets('a build error shows the readable panel instead of the red box', (WidgetTester tester) async {
    final RecordingEventSink events = RecordingEventSink();
    final ComponentSession session = ComponentSession(component: 'Exploding', events: events);
    final ErrorWidgetBuilder original = ErrorWidget.builder;
    ErrorWidget.builder = session.errorWidget;
    addTearDown(() => ErrorWidget.builder = original);

    await tester.pumpWidget(const Directionality(textDirection: TextDirection.ltr, child: Exploding()));
    expect(tester.takeException(), isA<StateError>());
    expect(find.byType(ComponentErrorView), findsOneWidget);
    expect(find.text('Preview failed: Exploding'), findsOneWidget);
    expect(find.textContaining('CartModel not found above Exploding'), findsOneWidget);
  });
}
