/// Debug-only runtime of Flutter Designer.
///
/// Normally you never import this library yourself: the Flutter Designer VS
/// Code extension generates `.dart_tool/flutter_designer/designer_main.dart`,
/// which installs [DesignerBinding] and then calls your app's `main()`.
library;

export 'src/binding.dart' show DesignerBinding;
export 'src/component/application_context.dart';
export 'src/inspector/inspector_sync.dart';
export 'src/component/component_error_view.dart';
export 'src/component/component_session.dart';
export 'src/designer_controller.dart' show DesignerController, PlacementRequest;
export 'src/interaction/drop_target.dart'
    show
        ContainerLayout,
        ContainerLayoutStrategy,
        DropKind,
        DropTarget,
        DropTargetResolver,
        FlexLayoutStrategy,
        ListBodyLayoutStrategy,
        ScrollViewLayoutStrategy,
        StackLayoutStrategy,
        WrapLayoutStrategy;
export 'src/interaction/hit_tester.dart' show DesignHitTester;
export 'src/interaction/keyboard.dart' show DesignerKeyCommand, DesignerKeymap;
export 'src/overlay/design_surface.dart' show DesignerSurface, PointerPassthroughPolicy, RenderDesignInput;
export 'src/overlay/overlay_painter.dart' show DesignOverlayPainter, DesignOverlayTheme;
export 'src/overlay/viewport.dart';
export 'src/preview_registry.dart';
export 'src/protocol.dart';
export 'src/service/event_sink.dart';
export 'src/service/service_extensions.dart';
export 'src/tree/design_tree.dart';
export 'src/tree/node_labeler.dart';
export 'src/tree/node_registry.dart';
export 'src/tree/source_location.dart';
