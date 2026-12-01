import 'dart:developer' as developer;

import 'package:flutter/widgets.dart';

import '../designer_controller.dart';
import '../protocol.dart';

/// Keeps the designer's selection and the Flutter Inspector's (DevTools'
/// Inspector embedded in the designer, IDE plugins) in step — in-process,
/// through the framework's public inspector API, so it does not depend on
/// DevTools internals ([ADR 0013](../../../../docs/adr/0013-official-tools-by-composition.md)).
///
/// * Designer → Inspector: the design node becomes the inspector selection;
///   while the IDE shows the Inspector ([DesignerController.announceToInspector])
///   it is announced with `developer.inspect`, which the Inspector follows.
/// * Inspector → designer: a widget selected in the Inspector selects its
///   nearest design node (a widget of the project), with reason `inspector`.
class InspectorSelectionSync {
  InspectorSelectionSync({
    required this.controller,
    InspectorSelection? selection,
    void Function(Object? object)? inspect,
  }) : _selection = selection ?? WidgetInspectorService.instance.selection,
       _inspect = inspect ?? developer.inspect;

  final DesignerController controller;
  final InspectorSelection _selection;
  final void Function(Object? object) _inspect;
  bool _mirroring = false;

  void attach() {
    controller.addSelectionObserver(_designerSelected);
    _selection.addListener(_inspectorSelected);
  }

  void detach() {
    controller.removeSelectionObserver(_designerSelected);
    _selection.removeListener(_inspectorSelected);
  }

  void _designerSelected(Element? node, SelectionReason reason) {
    // The Inspector keeps its own (possibly deeper) selection when it was
    // the one that selected.
    if (reason == SelectionReason.inspector || node == null || !node.mounted) return;
    if (_selection.currentElement == node) return;
    _mirroring = true;
    try {
      _selection.currentElement = node;
      if (controller.announceToInspector) _inspect(node);
    } finally {
      _mirroring = false;
    }
  }

  void _inspectorSelected() {
    if (_mirroring) return;
    final Element? element = _selection.currentElement;
    if (element == null || !element.mounted) return;
    controller.select(element, SelectionReason.inspector);
  }
}
