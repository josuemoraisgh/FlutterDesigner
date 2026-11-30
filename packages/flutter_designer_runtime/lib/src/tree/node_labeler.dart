import 'package:flutter/widgets.dart';

/// Produces a short human label for a widget (e.g. the text of a `Text`).
///
/// Open/closed: new widget kinds get labels by adding a [NodeLabeler] to the
/// [CompositeNodeLabeler] list, without touching the tree builder.
abstract interface class NodeLabeler {
  /// Returns a label, or null when this labeler does not handle [widget].
  String? labelFor(Widget widget);
}

class CompositeNodeLabeler implements NodeLabeler {
  const CompositeNodeLabeler(this.labelers);

  /// Default set of labelers for SDK widgets.
  static const CompositeNodeLabeler standard = CompositeNodeLabeler(<NodeLabeler>[
    TextNodeLabeler(),
    ImageNodeLabeler(),
  ]);

  final List<NodeLabeler> labelers;

  @override
  String? labelFor(Widget widget) {
    for (final NodeLabeler labeler in labelers) {
      final String? label = labeler.labelFor(widget);
      if (label != null) return label;
    }
    return null;
  }
}

String _quote(String text, {int max = 40}) {
  final String single = text.replaceAll('\n', r'\n');
  return single.length <= max ? '"$single"' : '"${single.substring(0, max - 1)}…"';
}

class TextNodeLabeler implements NodeLabeler {
  const TextNodeLabeler();

  @override
  String? labelFor(Widget widget) {
    if (widget is Text) {
      final String? text = widget.data ?? widget.textSpan?.toPlainText();
      return text == null ? null : _quote(text);
    }
    return null;
  }
}

class ImageNodeLabeler implements NodeLabeler {
  const ImageNodeLabeler();

  @override
  String? labelFor(Widget widget) {
    if (widget is Image) {
      final ImageProvider<Object> image = widget.image;
      if (image is AssetImage) return image.assetName;
      if (image is NetworkImage) return image.url;
    }
    return null;
  }
}
