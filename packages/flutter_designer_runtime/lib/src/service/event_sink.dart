import 'dart:developer' as developer;

import '../protocol.dart';

/// Outbound channel from the runtime to the IDE.
///
/// The controller depends on this abstraction, not on `dart:developer`, so it
/// can be tested with [RecordingEventSink] (Dependency Inversion).
abstract interface class DesignerEventSink {
  void post(String event, Map<String, Object?> data);
}

/// Posts events on the VM Service `Extension` stream.
class VmServiceEventSink implements DesignerEventSink {
  const VmServiceEventSink();

  @override
  void post(String event, Map<String, Object?> data) {
    developer.postEvent('${DesignerProtocol.eventPrefix}$event', data);
  }
}

/// Keeps events in memory (tests, diagnostics).
class RecordingEventSink implements DesignerEventSink {
  final List<(String, Map<String, Object?>)> events = <(String, Map<String, Object?>)>[];

  @override
  void post(String event, Map<String, Object?> data) => events.add((event, data));

  Iterable<Map<String, Object?>> ofKind(String kind) =>
      events.where(((String, Map<String, Object?>) e) => e.$1 == kind).map(((String, Map<String, Object?>) e) => e.$2);

  void clear() => events.clear();
}
