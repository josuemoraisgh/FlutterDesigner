import 'package:flutter/widgets.dart';

import '../designer_controller.dart';
import '../interaction/drop_target.dart';
import '../interaction/geometry.dart';
import '../protocol.dart';
import '../tree/design_tree.dart';

/// Visual style of the overlay.
@immutable
class DesignOverlayTheme {
  const DesignOverlayTheme({
    this.selection = const Color(0xFF2F80ED),
    this.hover = const Color(0xAA56CCF2),
    this.highlight = const Color(0xFF9B51E0),
    this.parent = const Color(0x882F80ED),
    this.drop = const Color(0xFFF2994A),
    this.labelText = const Color(0xFFFFFFFF),
  });

  final Color selection;
  final Color hover;
  final Color highlight;
  final Color parent;
  final Color drop;
  final Color labelText;
}

/// Paints selection, hover, IDE highlight, drop indicators and labels.
///
/// Pure painting: reads controller state, converts global rects to local
/// coordinates with [toLocal], never mutates anything.
class DesignOverlayPainter {
  const DesignOverlayPainter({this.theme = const DesignOverlayTheme()});

  final DesignOverlayTheme theme;

  void paint(Canvas canvas, Size size, DesignerController controller, Rect Function(Rect global) toLocal) {
    if (controller.mode != DesignerMode.design) return;

    _paintModeBadge(canvas, size);

    final Element? highlighted = controller.highlighted;
    if (highlighted != null) {
      final Rect? rect = ElementGeometry.globalRectOf(highlighted);
      if (rect != null) {
        final Rect local = toLocal(rect);
        canvas.drawRect(local, Paint()..color = theme.highlight.withValues(alpha: 0.12));
        _stroke(canvas, local, theme.highlight, 1.5);
      }
    }

    final Element? hovered = controller.hovered;
    final Element? selected = controller.selected;
    if (hovered != null && hovered != selected) {
      final Rect? rect = ElementGeometry.globalRectOf(hovered);
      if (rect != null) {
        final Rect local = toLocal(rect);
        _stroke(canvas, local, theme.hover, 1);
        if (controller.placement == null && controller.dragging == null) {
          _label(canvas, size, local, DesignTree.describeType(hovered.widget), theme.hover.withValues(alpha: 1));
        }
      }
    }

    for (final Element extra in controller.additionalSelection) {
      final Rect? rect = ElementGeometry.globalRectOf(extra);
      if (rect != null) _stroke(canvas, toLocal(rect), theme.selection.withValues(alpha: 0.7), 1.5);
    }

    if (selected != null) {
      final Element? parent = controller.tree.designParentOf(selected);
      final Rect? parentRect = parent == null ? null : ElementGeometry.globalRectOf(parent);
      if (parentRect != null) _dashed(canvas, toLocal(parentRect), theme.parent);
      final Rect? rect = ElementGeometry.globalRectOf(selected);
      if (rect != null) {
        final Rect local = toLocal(rect);
        _stroke(canvas, local, theme.selection, 2);
        _handles(canvas, local);
        final List<Element> ancestors = controller.tree.designAncestorsOf(selected);
        final String breadcrumb = <String>[
          for (final Element e in ancestors.take(3).toList().reversed) DesignTree.describeType(e.widget),
          DesignTree.describeType(selected.widget),
        ].join(' › ');
        final String dims = '${rect.width.toStringAsFixed(rect.width.truncateToDouble() == rect.width ? 0 : 1)}'
            ' × ${rect.height.toStringAsFixed(rect.height.truncateToDouble() == rect.height ? 0 : 1)}';
        _label(canvas, size, local, '${DesignTree.describeType(selected.widget)}  $dims\n$breadcrumb', theme.selection);
      }
    }

    final DropTarget? drop = controller.dropTarget;
    if (drop != null) {
      final Rect local = toLocal(drop.indicator);
      if (drop.kind == DropKind.list) {
        canvas.drawRRect(RRect.fromRectAndRadius(local, const Radius.circular(2)), Paint()..color = theme.drop);
        final Rect? parentRect = ElementGeometry.globalRectOf(drop.parent);
        if (parentRect != null) _dashed(canvas, toLocal(parentRect), theme.drop);
        _label(canvas, size, local, 'Insert into ${DesignTree.describeType(drop.parent.widget)}', theme.drop);
      } else {
        _stroke(canvas, local, theme.drop, 2);
        _label(canvas, size, local, 'Into ${DesignTree.describeType(drop.parent.widget)}', theme.drop);
      }
    }

    final Offset? pointer = controller.pointerPosition;
    final String? ghost = controller.placement != null
        ? '+ ${controller.placement!.label}'
        : controller.dragging != null
            ? 'Move ${DesignTree.describeType(controller.dragging!.widget)}'
            : null;
    if (ghost != null && pointer != null) {
      final Rect at = toLocal(Rect.fromLTWH(pointer.dx + 14, pointer.dy + 14, 0, 0));
      _chip(canvas, at.topLeft, ghost, theme.drop);
    }
  }

  void _paintModeBadge(Canvas canvas, Size size) {
    final TextPainter text = _text('DESIGN');
    final Rect rect = Rect.fromLTWH(size.width - text.width - 18, 6, text.width + 12, text.height + 6);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(4)),
      Paint()..color = theme.selection.withValues(alpha: 0.85),
    );
    text.paint(canvas, rect.topLeft + const Offset(6, 3));
    text.dispose();
  }

  void _stroke(Canvas canvas, Rect rect, Color color, double width) {
    canvas.drawRect(
      rect.deflate(width / 2),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..color = color,
    );
  }

  void _dashed(Canvas canvas, Rect rect, Color color) {
    final Paint paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = color;
    const double dash = 5;
    const double gap = 4;
    void line(Offset a, Offset b) {
      final double length = (b - a).distance;
      if (length == 0) return;
      final Offset dir = (b - a) / length;
      for (double d = 0; d < length; d += dash + gap) {
        canvas.drawLine(a + dir * d, a + dir * (d + dash).clamp(0, length), paint);
      }
    }

    line(rect.topLeft, rect.topRight);
    line(rect.topRight, rect.bottomRight);
    line(rect.bottomRight, rect.bottomLeft);
    line(rect.bottomLeft, rect.topLeft);
  }

  void _handles(Canvas canvas, Rect rect) {
    final Paint fill = Paint()..color = const Color(0xFFFFFFFF);
    final Paint border = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = theme.selection;
    for (final Offset corner in <Offset>[rect.topLeft, rect.topRight, rect.bottomLeft, rect.bottomRight]) {
      final Rect handle = Rect.fromCenter(center: corner, width: 6, height: 6);
      canvas.drawRect(handle, fill);
      canvas.drawRect(handle, border);
    }
  }

  void _label(Canvas canvas, Size size, Rect anchor, String text, Color color) {
    final TextPainter painter = _text(text);
    final double height = painter.height + 6;
    double top = anchor.top - height - 2;
    if (top < 0) top = anchor.bottom + 2;
    if (top + height > size.height) top = anchor.top + 2;
    double left = anchor.left;
    if (left + painter.width + 10 > size.width) left = size.width - painter.width - 10;
    if (left < 0) left = 0;
    _chipWith(canvas, Offset(left, top), painter, color);
  }

  void _chip(Canvas canvas, Offset at, String text, Color color) => _chipWith(canvas, at, _text(text), color);

  void _chipWith(Canvas canvas, Offset at, TextPainter painter, Color color) {
    final Rect rect = Rect.fromLTWH(at.dx, at.dy, painter.width + 10, painter.height + 6);
    canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(3)), Paint()..color = color);
    painter.paint(canvas, rect.topLeft + const Offset(5, 3));
    painter.dispose();
  }

  TextPainter _text(String text) => TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(color: theme.labelText, fontSize: 11, height: 1.25, fontFamily: 'Roboto'),
    ),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: 480);
}
