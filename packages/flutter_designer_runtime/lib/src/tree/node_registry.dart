import 'package:flutter/widgets.dart';

/// Assigns stable, opaque ids to [Element]s for the lifetime of the isolate.
///
/// Elements survive hot reload when their widget type is unchanged, so ids
/// survive it too. A hot restart creates a new isolate (new ids); the IDE then
/// re-resolves nodes by source location + occurrence.
///
/// Holds elements weakly so the registry never keeps a disposed subtree alive.
class NodeRegistry {
  final Expando<String> _ids = Expando<String>('flutter_designer.nodeId');
  final Map<String, WeakReference<Element>> _elements = <String, WeakReference<Element>>{};
  int _next = 0;

  String idOf(Element element) {
    final String? existing = _ids[element];
    if (existing != null) return existing;
    final String id = 'n${++_next}';
    _ids[element] = id;
    _elements[id] = WeakReference<Element>(element);
    return id;
  }

  /// The live element for [id], or null when it was unmounted or collected.
  Element? elementOf(String? id) {
    if (id == null) return null;
    final Element? element = _elements[id]?.target;
    if (element == null || !element.mounted) {
      _elements.remove(id);
      return null;
    }
    return element;
  }

  /// Drops entries whose elements are gone. Cheap; called after tree builds.
  void prune() {
    _elements.removeWhere((String _, WeakReference<Element> ref) {
      final Element? element = ref.target;
      return element == null || !element.mounted;
    });
  }

  int get length => _elements.length;
}
