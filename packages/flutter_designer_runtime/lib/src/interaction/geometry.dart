import 'package:flutter/widgets.dart';

/// Computes on-screen geometry of elements, in the global logical coordinate
/// space shared by pointer events and `RenderBox.globalToLocal`.
abstract final class ElementGeometry {
  /// Bounding rectangle of [element]'s nearest render object, or null when it
  /// is not laid out / attached.
  static Rect? globalRectOf(Element element) {
    if (!element.mounted) return null;
    final RenderObject? renderObject = element.findRenderObject();
    return globalRectOfRenderObject(renderObject);
  }

  static Rect? globalRectOfRenderObject(RenderObject? renderObject) {
    if (renderObject == null || !renderObject.attached) return null;
    final Rect local;
    if (renderObject is RenderBox) {
      if (!renderObject.hasSize) return null;
      local = Offset.zero & renderObject.size;
    } else {
      local = renderObject.paintBounds;
    }
    final Matrix4 transform = renderObject.getTransformTo(null);
    return MatrixUtils.transformRect(transform, local);
  }
}
