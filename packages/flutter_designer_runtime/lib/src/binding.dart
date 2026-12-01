import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'component/application_context.dart';
import 'component/component_session.dart';
import 'designer_controller.dart';
import 'inspector/inspector_sync.dart';
import 'preview_registry.dart';
import 'overlay/design_surface.dart';
import 'protocol.dart';
import 'service/event_sink.dart';
import 'service/service_extensions.dart';
import 'tree/design_tree.dart';
import 'tree/node_registry.dart';
import 'tree/source_location.dart';

/// Widgets binding that turns a debug app into a live design surface.
///
/// Installed *before* the app's own `main()` by the generated designer
/// entrypoint (`.dart_tool/flutter_designer/designer_main.dart`), so the
/// user's code needs no changes: `runApp` -> `WidgetsFlutterBinding
/// .ensureInitialized()` returns this instance, and [wrapWithDefaultView]
/// places the [DesignerSurface] between the `View` and the app.
///
/// This class is also the composition root of the runtime: it wires concrete
/// implementations (VM-service event sink and registrar) into the controller.
class DesignerBinding extends WidgetsFlutterBinding implements PointerPassthroughPolicy {
  DesignerBinding._(List<String> projectRoots, this._previews, this._previewHost, this._themeSnapshot)
    : _scope = ProjectScope(projectRoots);

  final Map<String, Object?> Function(BuildContext context)? _themeSnapshot;

  final Map<String, Widget Function()> _previews;
  final Widget Function(Widget child)? _previewHost;

  final ProjectScope _scope;
  late final DesignerController controller = DesignerController(
    tree: DesignTree(registry: NodeRegistry(), scope: _scope),
    events: const VmServiceEventSink(),
    previews: PreviewRegistry(_previews, host: _previewHost, themeSnapshot: _themeSnapshot),
  );

  bool _dispatchingSignal = false;

  /// The active designer binding, or null when the app was started normally.
  static DesignerBinding? get instance {
    final WidgetsBinding binding = WidgetsBinding.instance;
    return binding is DesignerBinding ? binding : null;
  }

  /// Installs the designer binding. Must run before anything else creates a
  /// binding (i.e. before the app's `main`).
  ///
  /// Outside debug mode this is exactly `WidgetsFlutterBinding.ensureInitialized()`
  /// (defense in depth: the designer entrypoint should never be built for
  /// release, and `kDebugMode` is a compile-time constant, so the designer
  /// code below is tree-shaken from non-debug builds).
  /// [component]: this run hosts one component in isolation (a Component
  /// Session) rather than the application; build errors are then shown as
  /// a readable panel and reported to the IDE.
  /// [componentPage]: Application Context — the app's own `main()` runs and
  /// this page is pushed on top of its root Navigator (see
  /// [ApplicationContextHost]).
  static WidgetsBinding ensureInitialized({
    List<String> projectRoots = const <String>[],
    Map<String, Widget Function()> previews = const <String, Widget Function()>{},
    Widget Function(Widget child)? previewHost,
    Map<String, Object?> Function(BuildContext context)? themeSnapshot,
    String? component,
    Widget Function()? componentPage,
  }) {
    if (!kDebugMode) return WidgetsFlutterBinding.ensureInitialized();
    try {
      final WidgetsBinding existing = WidgetsBinding.instance;
      if (existing is! DesignerBinding) {
        debugPrint(
          '[flutter_designer] A ${existing.runtimeType} was created before the designer binding; '
          'design mode is unavailable for this run.',
        );
      }
      return existing;
    } on FlutterError {
      // No binding yet: install ours.
    }
    final DesignerBinding binding = DesignerBinding._(projectRoots, previews, previewHost, themeSnapshot);
    if (component != null) binding._hostComponent(component, componentPage);
    return binding;
  }

  void _hostComponent(String component, Widget Function()? page) {
    controller.component = component;
    controller.applicationContext = page != null;
    ComponentSession(component: component, events: controller.events).install();
    if (page != null) ApplicationContextHost(component: component, page: page, controller: controller).start();
  }

  @override
  bool get bypassDesignLayer => _dispatchingSignal;

  @override
  void initServiceExtensions() {
    super.initServiceExtensions();
    if (!kDebugMode) return;
    DesignerServiceExtensions(
      controller: controller,
      scope: _scope,
      pointerDispatcher: handlePointerEvent,
    ).registerAll(const DeveloperServiceExtensionRegistrar());
    controller.attachToScheduler(this);
    InspectorSelectionSync(controller: controller).attach();
    const VmServiceEventSink().post(DesignerEvents.ready, <String, Object?>{
      'protocolVersion': DesignerProtocol.version,
      'runtimeVersion': DesignerProtocol.runtimeVersion,
    });
  }

  @override
  Widget wrapWithDefaultView(Widget rootWidget) {
    return super.wrapWithDefaultView(
      DesignerSurface(controller: controller, passthrough: this, child: rootWidget),
    );
  }

  @override
  void handlePointerEvent(PointerEvent event) {
    // Scroll-wheel/trackpad signals bypass the design layer so content can be
    // scrolled to reach widgets while designing.
    _dispatchingSignal = event is PointerSignalEvent || event is PointerPanZoomStartEvent;
    try {
      super.handlePointerEvent(event);
    } finally {
      _dispatchingSignal = false;
    }
  }

  @override
  Future<void> performReassemble() async {
    await super.performReassemble();
    controller.handleReassemble();
  }
}
