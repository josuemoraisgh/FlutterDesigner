import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../tree/design_tree.dart';
import 'geometry.dart';
import 'hit_tester.dart';

/// Where a dragged/placed widget would land, expressed in *runtime* terms:
/// a container design node plus the sibling design nodes it lands between.
///
/// The IDE maps these to source (the code engine finds the collection element
/// holding each sibling), so `if`/`for`/spread elements stay intact.
@immutable
class DropTarget {
  const DropTarget({
    required this.parent,
    required this.kind,
    this.before,
    this.after,
    required this.indicator,
    required this.axis,
    this.position,
  });

  /// Pointer position relative to [parent]'s top-left for z-ordered
  /// containers (Stack): where a `Positioned` should go.
  final Offset? position;

  /// Container design node receiving the widget.
  final Element parent;

  final DropKind kind;

  /// Sibling the new widget is inserted before (null = at the end).
  final Element? before;

  /// Sibling the new widget is inserted after (null = at the start).
  final Element? after;

  /// Global rect drawn as the "DROP HERE" indicator (a line for list
  /// insertions, the parent bounds for `into`).
  final Rect indicator;

  final Axis? axis;
}

enum DropKind {
  /// Insert into an ordered children list (Row/Column/Wrap/Stack…).
  list,

  /// Put into the widget itself; the code engine decides the slot (`child`,
  /// `body`…) or proposes wrapping (Column/Row) when it is occupied.
  into,
}

/// How a container orders its children.
@immutable
class ContainerLayout {
  const ContainerLayout(this.axis, {this.ordered = true});

  final Axis axis;

  /// False for z-ordered containers (Stack): drops always append on top.
  final bool ordered;
}

/// Strategy recognizing one family of multi-child containers. New layouts
/// (slivers, custom containers, package widgets) plug in here (open/closed).
abstract interface class ContainerLayoutStrategy {
  /// Layout of [element] if this strategy understands it, otherwise null.
  /// [renderObject] is the element's nearest render object.
  ContainerLayout? layoutOf(Element element, RenderObject renderObject);
}

class FlexLayoutStrategy implements ContainerLayoutStrategy {
  const FlexLayoutStrategy();

  @override
  ContainerLayout? layoutOf(Element element, RenderObject renderObject) =>
      renderObject is RenderFlex ? ContainerLayout(renderObject.direction) : null;
}

class WrapLayoutStrategy implements ContainerLayoutStrategy {
  const WrapLayoutStrategy();

  @override
  ContainerLayout? layoutOf(Element element, RenderObject renderObject) =>
      renderObject is RenderWrap ? ContainerLayout(renderObject.direction) : null;
}

class ListBodyLayoutStrategy implements ContainerLayoutStrategy {
  const ListBodyLayoutStrategy();

  @override
  ContainerLayout? layoutOf(Element element, RenderObject renderObject) => renderObject is RenderListBody
      ? ContainerLayout(axisDirectionToAxis(renderObject.axisDirection))
      : null;
}

class ScrollViewLayoutStrategy implements ContainerLayoutStrategy {
  const ScrollViewLayoutStrategy();

  @override
  ContainerLayout? layoutOf(Element element, RenderObject renderObject) {
    final Widget widget = element.widget;
    return widget is BoxScrollView ? ContainerLayout(widget.scrollDirection) : null;
  }
}

class StackLayoutStrategy implements ContainerLayoutStrategy {
  const StackLayoutStrategy();

  @override
  ContainerLayout? layoutOf(Element element, RenderObject renderObject) =>
      renderObject is RenderStack ? const ContainerLayout(Axis.vertical, ordered: false) : null;
}

/// Resolves drop targets under the pointer.
class DropTargetResolver {
  const DropTargetResolver({
    this.hitTester = const DesignHitTester(),
    this.strategies = const <ContainerLayoutStrategy>[
      FlexLayoutStrategy(),
      WrapLayoutStrategy(),
      ListBodyLayoutStrategy(),
      ScrollViewLayoutStrategy(),
      StackLayoutStrategy(),
    ],
  });

  final DesignHitTester hitTester;
  final List<ContainerLayoutStrategy> strategies;

  /// [exclude] is the node being moved: it and its subtree are never targets.
  DropTarget? resolve(Offset position, RenderObject root, DesignTree tree, {Element? exclude}) {
    Element? node = hitTester.designNodeAt(position, root, tree);
    if (node == null) return null;
    if (exclude != null && _isSelfOrDescendant(node, exclude)) {
      node = tree.designParentOf(exclude);
      if (node == null) return null;
    }

    // Walk up from the hovered node to the first ordered container; the child
    // of that container on the path decides before/after.
    Element? container = node;
    while (container != null) {
      final ContainerLayout? layout = _containerLayout(container, tree);
      if (layout != null) {
        return _listTarget(container, layout, position, tree, exclude);
      }
      container = tree.designParentOf(container);
    }
    final Rect? bounds = ElementGeometry.globalRectOf(node);
    if (bounds == null) return null;
    return DropTarget(parent: node, kind: DropKind.into, indicator: bounds, axis: null);
  }

  ContainerLayout? _containerLayout(Element element, DesignTree tree) {
    // Only the container's own render object counts: a design node whose
    // nearest render object belongs to a *different* design node (e.g. a
    // StatelessWidget returning a Column) is not itself the list owner.
    final RenderObject? renderObject = element.findRenderObject();
    if (renderObject == null) return null;
    final Element? owner = HitTesterOwnership.designOwnerOf(renderObject, tree);
    if (owner != element) return null;
    for (final ContainerLayoutStrategy strategy in strategies) {
      final ContainerLayout? layout = strategy.layoutOf(element, renderObject);
      if (layout != null) return layout;
    }
    return null;
  }

  DropTarget? _listTarget(
    Element container,
    ContainerLayout layout,
    Offset position,
    DesignTree tree,
    Element? exclude,
  ) {
    final Axis axis = layout.axis;
    final Rect? containerRect = ElementGeometry.globalRectOf(container);
    if (containerRect == null) return null;
    final List<(Element, Rect)> children = <(Element, Rect)>[
      for (final Element child in tree.designChildrenOf(container))
        if (child != exclude)
          if (ElementGeometry.globalRectOf(child) case final Rect rect) (child, rect),
    ];

    double main(Offset o) => axis == Axis.vertical ? o.dy : o.dx;
    double center(Rect r) => axis == Axis.vertical ? r.center.dy : r.center.dx;

    int index = children.length;
    for (int i = 0; layout.ordered && i < children.length; i++) {
      if (main(position) < center(children[i].$2)) {
        index = i;
        break;
      }
    }
    final Element? before = index < children.length ? children[index].$1 : null;
    final Element? after = index > 0 ? children[index - 1].$1 : null;
    return DropTarget(
      parent: container,
      kind: DropKind.list,
      before: before,
      after: after,
      axis: axis,
      indicator: layout.ordered
          ? _indicator(containerRect, axis, after == null ? null : _rectOf(children, after), before == null ? null : _rectOf(children, before))
          : Rect.fromCenter(center: position, width: 12, height: 12),
      position: layout.ordered ? null : _local(container, position, containerRect),
    );
  }

  /// [global] in [container]'s local logical coordinates (honors transforms
  /// such as the viewport's FittedBox scale).
  static Offset _local(Element container, Offset global, Rect fallbackRect) {
    final RenderObject? ro = container.findRenderObject();
    return ro is RenderBox && ro.hasSize ? ro.globalToLocal(global) : global - fallbackRect.topLeft;
  }

  static Rect _rectOf(List<(Element, Rect)> children, Element element) =>
      children.firstWhere(((Element, Rect) c) => c.$1 == element).$2;

  static Rect _indicator(Rect container, Axis axis, Rect? after, Rect? before) {
    const double thickness = 3;
    final double position;
    if (after != null && before != null) {
      position = axis == Axis.vertical ? (after.bottom + before.top) / 2 : (after.right + before.left) / 2;
    } else if (after != null) {
      position = axis == Axis.vertical ? after.bottom : after.right;
    } else if (before != null) {
      position = axis == Axis.vertical ? before.top : before.left;
    } else {
      position = axis == Axis.vertical ? container.top + thickness : container.left + thickness;
    }
    return axis == Axis.vertical
        ? Rect.fromLTRB(container.left, position - thickness / 2, container.right, position + thickness / 2)
        : Rect.fromLTRB(position - thickness / 2, container.top, position + thickness / 2, container.bottom);
  }

  static bool _isSelfOrDescendant(Element node, Element ancestor) {
    if (node == ancestor) return true;
    bool found = false;
    node.visitAncestorElements((Element e) {
      if (e == ancestor) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }
}

/// Helpers mapping render objects back to their owning design node.
abstract final class HitTesterOwnership {
  static Element? designOwnerOf(RenderObject renderObject, DesignTree tree) {
    final Element? creator = DesignHitTester.creatorElementOf(renderObject);
    return creator == null ? null : tree.designNodeAtOrAbove(creator);
  }
}
