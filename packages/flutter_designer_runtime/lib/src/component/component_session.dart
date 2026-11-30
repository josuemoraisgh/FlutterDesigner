import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../protocol.dart';
import '../service/event_sink.dart';
import 'component_error_view.dart';

/// What changes when the app hosts ONE component in isolation (a Component
/// Session) instead of the application: a build error becomes a readable
/// panel instead of Flutter's red box (§37), and every framework error is
/// reported to the IDE as a `componentError` event (§36), which offers the
/// actions (stack trace, open source, provide values, retry).
class ComponentSession {
  ComponentSession({required this.component, required this.events});

  final String component;
  final DesignerEventSink events;

  /// Lines of stack trace sent to the IDE.
  static const int stackLines = 40;

  Widget errorWidget(FlutterErrorDetails details) => ComponentErrorView(component: component, details: details);

  void report(FlutterErrorDetails details) {
    events.post(DesignerEvents.componentError, <String, Object?>{
      'component': component,
      'message': details.exceptionAsString(),
      'library': details.library,
      'stack': details.stack?.toString().split('\n').take(stackLines).join('\n'),
    });
  }

  /// Installs [errorWidget] and chains [report] after the current
  /// `FlutterError.onError` (which still prints to the console).
  void install() {
    ErrorWidget.builder = errorWidget;
    final FlutterExceptionHandler? previous = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      previous?.call(details);
      report(details);
    };
  }
}
