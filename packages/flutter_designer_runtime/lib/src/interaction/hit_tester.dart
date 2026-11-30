import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../tree/design_tree.dart';

/// Geometric hit testing over the render tree, mirroring the semantics of the
/// Flutter Inspector's select mode: every onstage render object whose bounds
/// contain the point is a candidate (not only objects that accept pointer
/// events), honoring paint transforms and approximate paint clips, ordered by
/// smallest area first.
///
/// A geometric test is required because many layout widgets (Padding,
/// SizedBox, Align…) never "hit" in [RenderBox.hitTest], yet must be
/// selectable in a designer.
class DesignHitTester {
  const DesignHitTester({this.edgeHitMargin = 2.0});

  /// Points this close to an object's edge give it priority, so thin wrappers
  /// remain selectable.
  final double edgeHitMargin;

  /// Render objects under [globalPosition], best candidate first.
  List<RenderObject> hitTest(Offset globalPosition, RenderObject root) {
    final List<RenderObject> regularHits = <RenderObject>[];
    final List<RenderObject> edgeHits = <RenderObject>[];
    _hitTestHelper(regularHits, edgeHits, globalPosition, root, root.getTransformTo(null));

    double area(RenderObject object) {
      final Size size = object.semanticBounds.size;
      return size.width * size.height;
    }

    regularHits.sort((RenderObject a, RenderObject b) => area(a).compareTo(area(b)));
    final Set<RenderObject> edgeSet = edgeHits.toSet();
    return <RenderObject>[...edgeHits, ...regularHits.where((RenderObject o) => !edgeSet.contains(o))];
  }

  bool _hitTestHelper(
    List<RenderObject> hits,
    List<RenderObject> edgeHits,
    Offset position,
    RenderObject object,
    Matrix4 transform,
  ) {
    bool hit = false;
    final Matrix4? inverse = Matrix4.tryInvert(transform);
    if (inverse == null) return false;
    final Offset localPosition = MatrixUtils.transformPoint(inverse, position);

    final List<DiagnosticsNode> children = object.debugDescribeChildren();
    for (int i = children.length - 1; i >= 0; i -= 1) {
      final DiagnosticsNode diagnostics = children[i];
      final Object? value = diagnostics.value;
      if (diagnostics.style == DiagnosticsTreeStyle.offstage || value is! RenderObject) continue;
      final Rect? paintClip = object.describeApproximatePaintClip(value);
      if (paintClip != null && !paintClip.contains(localPosition)) continue;
      final Matrix4 childTransform = transform.clone();
      object.applyPaintTransform(value, childTransform);
      if (_hitTestHelper(hits, edgeHits, position, value, childTransform)) hit = true;
    }

    final Rect bounds = object.semanticBounds;
    if (bounds.contains(localPosition)) {
      hit = true;
      if (!bounds.deflate(edgeHitMargin).contains(localPosition)) edgeHits.add(object);
    }
    if (hit) hits.add(object);
    return hit;
  }

  /// Resolves the design node (project widget) the user most likely meant at
  /// [globalPosition]: the design node owning the best render candidate.
  Element? designNodeAt(Offset globalPosition, RenderObject root, DesignTree tree) {
    for (final RenderObject candidate in hitTest(globalPosition, root)) {
      final Element? creator = creatorElementOf(candidate);
      if (creator == null) continue;
      final Element? node = tree.designNodeAtOrAbove(creator);
      if (node != null) return node;
    }
    return null;
  }

  /// The element that created [renderObject] (debug builds only).
  static Element? creatorElementOf(RenderObject renderObject) {
    final Object? creator = renderObject.debugCreator;
    if (creator is DebugCreator) return creator.element;
    return null;
  }
}
