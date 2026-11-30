import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../designer_controller.dart';
import 'overlay_painter.dart';
import 'viewport.dart';

/// Decides whether a pointer event currently being dispatched may bypass the
/// design layer (scroll wheel / trackpad signals keep scrolling the app).
abstract interface class PointerPassthroughPolicy {
  bool get bypassDesignLayer;
}

/// Root widget installed above the user's app by the designer binding.
///
/// Layout: a [Stack] (tight, passthrough constraints) whose first child is the
/// untouched app and whose second child is the design input layer. The app
/// subtree keeps its element identity across mode switches: nothing above it
/// is rebuilt structurally, so switching RUN <-> DESIGN never resets state.
class DesignerSurface extends StatelessWidget {
  const DesignerSurface({
    super.key,
    required this.controller,
    required this.passthrough,
    required this.child,
    this.painter = const DesignOverlayPainter(),
  });

  final DesignerController controller;
  final PointerPassthroughPolicy passthrough;
  final DesignOverlayPainter painter;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // The app gets its own layer so screenshots never include the
          // designer overlay (and overlay repaints never repaint the app).
          ViewportFrame(
            viewport: controller.viewport,
            child: KeyedSubtree(key: controller.appKey, child: RepaintBoundary(child: child)),
          ),
          _DesignInputLayer(controller: controller, passthrough: passthrough, painter: painter),
          // Offscreen host for palette previews: laid out and painted (so it
          // can be captured) but far outside the visible area.
          Positioned(
            left: -100000,
            top: 0,
            width: 480,
            height: 360,
            child: IgnorePointer(
              child: ValueListenableBuilder<Widget?>(
                valueListenable: controller.previewWidget,
                builder: (BuildContext context, Widget? preview, Widget? _) => preview == null
                    ? const SizedBox.shrink()
                    : Align(
                        alignment: Alignment.topLeft,
                        child: RepaintBoundary(key: controller.previewKey, child: preview),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DesignInputLayer extends LeafRenderObjectWidget {
  const _DesignInputLayer({required this.controller, required this.passthrough, required this.painter});

  final DesignerController controller;
  final PointerPassthroughPolicy passthrough;
  final DesignOverlayPainter painter;

  @override
  RenderDesignInput createRenderObject(BuildContext context) =>
      RenderDesignInput(controller: controller, passthrough: passthrough, painter: painter);

  @override
  void updateRenderObject(BuildContext context, RenderDesignInput renderObject) {
    renderObject
      ..controller = controller
      ..passthrough = passthrough
      ..painter = painter;
  }
}

/// Full-size box on top of the app.
///
///  * RUN mode: invisible to hit testing → the app receives every event.
///  * DESIGN mode: opaque to hit testing → taps never reach `onPressed`,
///    `onTap`, navigation, etc.; events are forwarded to the controller.
///
/// It is a repaint boundary, so overlay repaints never repaint the app.
class RenderDesignInput extends RenderBox {
  RenderDesignInput({
    required DesignerController controller,
    required this.passthrough,
    required DesignOverlayPainter painter,
  }) : _controller = controller, // ignore: prefer_initializing_formals
       _painter = painter; // ignore: prefer_initializing_formals

  DesignerController _controller;
  DesignerController get controller => _controller;
  set controller(DesignerController value) {
    if (identical(value, _controller)) return;
    if (attached) _controller.removeListener(markNeedsPaint);
    _controller = value;
    if (attached) _controller.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  PointerPassthroughPolicy passthrough;

  DesignOverlayPainter _painter;
  set painter(DesignOverlayPainter value) {
    if (identical(value, _painter)) return;
    _painter = value;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _controller.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _controller.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!_controller.capturesInput || passthrough.bypassDesignLayer) return false;
    if (!size.contains(position)) return false;
    result.add(BoxHitTestEntry(this, position));
    return true;
  }

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void handleEvent(PointerEvent event, BoxHitTestEntry entry) {
    _controller.handlePointerEvent(event);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final Matrix4 toLocal = Matrix4.tryInvert(getTransformTo(null)) ?? Matrix4.identity();
    final Canvas canvas = context.canvas;
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    _painter.paint(canvas, size, _controller, (Rect global) => MatrixUtils.transformRect(toLocal, global));
    canvas.restore();
  }
}
