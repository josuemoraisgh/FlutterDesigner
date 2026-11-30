import 'package:flutter/widgets.dart';

import 'node_labeler.dart';
import 'node_registry.dart';
import 'source_location.dart';

/// Projection of the live [Element] tree onto "design nodes": elements whose
/// widget was constructed in a project source file. Framework-internal
/// widgets (created inside SDK/package build methods) are skipped, exactly
/// like the Flutter Inspector summary tree.
///
/// Responsibility: structural queries over the runtime tree. It does not
/// paint, hit test or talk to the IDE.
class DesignTree {
  DesignTree({
    required this.registry,
    required this.scope,
    this.locator = const CreationLocationSourceLocator(),
    this.labeler = CompositeNodeLabeler.standard,
  });

  final NodeRegistry registry;
  final ProjectScope scope;
  final SourceLocator locator;
  final NodeLabeler labeler;

  SourceLocation? locationOf(Element element) => locator.locationOf(element.widget);

  bool isDesignNode(Element element) {
    final SourceLocation? location = locationOf(element);
    return location != null && scope.contains(location);
  }

  /// Nearest design node at or above [element].
  Element? designNodeAtOrAbove(Element element) {
    if (isDesignNode(element)) return element;
    return designParentOf(element);
  }

  /// Nearest strict ancestor that is a design node.
  Element? designParentOf(Element element) {
    Element? result;
    element.visitAncestorElements((Element ancestor) {
      if (isDesignNode(ancestor)) {
        result = ancestor;
        return false;
      }
      return true;
    });
    return result;
  }

  /// Design ancestors, nearest first.
  List<Element> designAncestorsOf(Element element) {
    final List<Element> result = <Element>[];
    element.visitAncestorElements((Element ancestor) {
      if (isDesignNode(ancestor)) result.add(ancestor);
      return true;
    });
    return result;
  }

  /// Nearest onstage design descendants of [element] (not [element] itself).
  List<Element> designChildrenOf(Element element) {
    final List<Element> result = <Element>[];
    void visit(Element child) {
      if (isDesignNode(child)) {
        result.add(child);
      } else {
        child.debugVisitOnstageChildren(visit);
      }
    }

    element.debugVisitOnstageChildren(visit);
    return result;
  }

  /// Builds an immutable snapshot of the whole design tree under [root].
  DesignTreeSnapshot snapshot(Element root) {
    final Map<String, int> occurrences = <String, int>{};
    final Map<Element, DesignNodeSnapshot> byElement = <Element, DesignNodeSnapshot>{};
    int fingerprint = 17;

    List<DesignNodeSnapshot> visitChildren(Element element) {
      final List<DesignNodeSnapshot> children = <DesignNodeSnapshot>[];
      void visit(Element child) {
        final SourceLocation? location = locationOf(child);
        if (location != null && scope.contains(location)) {
          final int occurrence = occurrences.update(location.key, (int n) => n + 1, ifAbsent: () => 0);
          fingerprint = Object.hash(fingerprint, location.key, child.widget.runtimeType);
          final List<DesignNodeSnapshot> grandChildren = visitChildren(child);
          fingerprint = Object.hash(fingerprint, grandChildren.length);
          final DesignNodeSnapshot node = DesignNodeSnapshot(
            element: child,
            id: registry.idOf(child),
            type: describeType(child.widget),
            location: location,
            occurrence: occurrence,
            label: labeler.labelFor(child.widget),
            children: grandChildren,
          );
          byElement[child] = node;
          children.add(node);
        } else {
          child.debugVisitOnstageChildren(visit);
        }
      }

      element.debugVisitOnstageChildren(visit);
      return children;
    }

    final List<DesignNodeSnapshot> roots = visitChildren(root);
    registry.prune();
    return DesignTreeSnapshot(roots: roots, byElement: byElement, fingerprint: fingerprint);
  }

  /// Finds the [occurrence]-th onstage design node created at [location].
  Element? findByLocation(Element root, SourceLocation location, {int occurrence = 0}) {
    final DesignTreeSnapshot tree = snapshot(root);
    DesignNodeSnapshot? best;
    for (final DesignNodeSnapshot node in tree.byElement.values) {
      if (node.location != location) continue;
      if (node.occurrence == occurrence) return node.element;
      // Fall back to the closest occurrence if the requested one vanished
      // (e.g. a list shrank after hot reload).
      if (best == null || (node.occurrence - occurrence).abs() < (best.occurrence - occurrence).abs()) {
        best = node;
      }
    }
    return best?.element;
  }

  /// Short type name, e.g. `ElevatedButton` or `ValueListenableBuilder<int>`.
  static String describeType(Widget widget) => widget.runtimeType.toString();

  /// Detailed description of one node, used by the properties/selection UI.
  Map<String, Object?> describe(Element element, {required DesignTreeSnapshot? tree}) {
    final SourceLocation? location = locationOf(element);
    final RenderObject? renderObject = element.findRenderObject();
    final List<Element> ancestors = designAncestorsOf(element);
    final DesignNodeSnapshot? snapshotNode = tree?.byElement[element];
    return <String, Object?>{
      'id': registry.idOf(element),
      'type': describeType(element.widget),
      'location': location?.toJson(),
      'occurrence': snapshotNode?.occurrence ?? 0,
      'instances': tree?.byElement.values.where((DesignNodeSnapshot n) => n.location == location).length ?? 1,
      'label': labeler.labelFor(element.widget),
      'widget': element.widget.toStringShort(),
      'renderObject': renderObject?.runtimeType.toString(),
      'size': _sizeOf(renderObject),
      'constraints': _constraintsOf(renderObject),
      'ancestors': <Map<String, Object?>>[
        for (final Element ancestor in ancestors)
          <String, Object?>{
            'id': registry.idOf(ancestor),
            'type': describeType(ancestor.widget),
            'location': locationOf(ancestor)?.toJson(),
          },
      ],
      'childCount': designChildrenOf(element).length,
    };
  }

  static List<double>? _sizeOf(RenderObject? renderObject) {
    if (renderObject is RenderBox && renderObject.hasSize) {
      return <double>[renderObject.size.width, renderObject.size.height];
    }
    if (renderObject != null && renderObject.attached) {
      final Rect bounds = renderObject.paintBounds;
      return <double>[bounds.width, bounds.height];
    }
    return null;
  }

  static String? _constraintsOf(RenderObject? renderObject) {
    if (renderObject is! RenderBox || !renderObject.hasSize) return null;
    return renderObject.constraints.toString();
  }
}

/// Immutable result of [DesignTree.snapshot].
class DesignTreeSnapshot {
  DesignTreeSnapshot({required this.roots, required this.byElement, required this.fingerprint});

  final List<DesignNodeSnapshot> roots;
  final Map<Element, DesignNodeSnapshot> byElement;

  /// Structural hash: changes when design nodes are added/removed/reordered.
  final int fingerprint;

  Map<String, Object?> toJson() => <String, Object?>{
    'fingerprint': fingerprint,
    'nodeCount': byElement.length,
    'roots': <Map<String, Object?>>[for (final DesignNodeSnapshot r in roots) r.toJson()],
  };
}

class DesignNodeSnapshot {
  DesignNodeSnapshot({
    required this.element,
    required this.id,
    required this.type,
    required this.location,
    required this.occurrence,
    required this.label,
    required this.children,
  });

  final Element element;
  final String id;
  final String type;
  final SourceLocation location;

  /// Index among design nodes sharing [location], in tree pre-order. Non-zero
  /// occurrences reveal generated nodes (loops, builders, helper calls).
  final int occurrence;
  final String? label;
  final List<DesignNodeSnapshot> children;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'type': type,
    'location': location.toJson(),
    'occurrence': occurrence,
    if (label != null) 'label': label,
    'children': <Map<String, Object?>>[for (final DesignNodeSnapshot c in children) c.toJson()],
  };
}
