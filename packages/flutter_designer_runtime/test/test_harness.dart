import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_designer_runtime/flutter_designer_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// Wires a [DesignerController] around a test app the same way
/// `DesignerBinding.wrapWithDefaultView` does in a real run.
class DesignerHarness implements PointerPassthroughPolicy {
  DesignerHarness({PreviewRegistry previews = const PreviewRegistry.empty()}) {
    // Widgets constructed in test files are "project" widgets.
    scope = ProjectScope(<String>[Uri.directory('${Directory.current.path}/test').toString()]);
    tree = DesignTree(registry: NodeRegistry(), scope: scope);
    controller = DesignerController(tree: tree, events: events, leaseTimeout: const Duration(days: 1), previews: previews);
    extensions = DesignerServiceExtensions(controller: controller, scope: scope);
    extensions.registerAll(registrar);
  }

  final RecordingEventSink events = RecordingEventSink();
  final InMemoryServiceExtensionRegistrar registrar = InMemoryServiceExtensionRegistrar();
  late final ProjectScope scope;
  late final DesignTree tree;
  late final DesignerController controller;
  late final DesignerServiceExtensions extensions;

  @override
  bool bypassDesignLayer = false;

  Widget wrap(Widget app) => DesignerSurface(controller: controller, passthrough: this, child: app);

  Future<void> pump(WidgetTester tester, Widget app) async {
    await tester.pumpWidget(wrap(app));
    controller.attachToScheduler(tester.binding);
  }

  Map<String, Object?>? lastSelection() {
    final Iterable<Map<String, Object?>> all = events.ofKind(DesignerEvents.selectionChanged);
    return all.isEmpty ? null : all.last['node'] as Map<String, Object?>?;
  }
}
