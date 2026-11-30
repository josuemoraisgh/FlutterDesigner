import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';

import 'widget_node.dart';

/// A copied widget: its exact source plus the imports it relies on, so it can
/// be pasted into another file with correct imports (and prefixes).
class CopiedWidget {
  CopiedWidget({required this.source, required this.imports, required this.className});

  final String source;
  final List<Map<String, Object?>> imports;
  final String className;

  Map<String, Object?> toJson() => <String, Object?>{'source': source, 'imports': imports, 'className': className};
}

/// Computes which import directives of the source file a widget expression
/// depends on, from the resolved element of every identifier it uses.
abstract final class WidgetClipboard {
  static CopiedWidget copy(ResolvedUnitResult unit, WidgetNode node) {
    final _References refs = _References();
    node.expression.accept(refs);
    final LibraryElement current = unit.libraryElement;
    final List<Map<String, Object?>> imports = <Map<String, Object?>>[];
    final Set<String> seen = <String>{};
    for (final LibraryImport import in unit.libraryFragment.libraryImports) {
      final LibraryElement? imported = import.importedLibrary;
      if (imported == null) continue;
      final String? prefix = import.prefix?.element.name;
      final bool used = refs.elements.any((Element e) {
        if (e.library == current || e.library?.isDartCore == true) return false;
        final String? name = e.name;
        if (name == null) return false;
        if (prefix != null && !refs.prefixes.contains(prefix)) return false;
        // Prefixed imports index their names as `prefix.Name`.
        return import.namespace.get2(name) == e || (prefix != null && import.namespace.get2('$prefix.$name') == e);
      });
      final String uri = imported.uri.toString();
      if (used && seen.add('$uri#$prefix')) {
        imports.add(<String, Object?>{'uri': uri, 'prefix': ?prefix});
      }
    }
    return CopiedWidget(
      source: unit.content.substring(node.offset, node.end),
      imports: imports,
      className: node.className,
    );
  }
}

class _References extends RecursiveAstVisitor<void> {
  final Set<Element> elements = <Element>{};
  final Set<String> prefixes = <String>{};

  void _add(Element? element) {
    if (element == null) return;
    // Static members (`Colors.blue`) resolve through their enclosing class.
    final Element? enclosing = element.enclosingElement;
    if (enclosing is InterfaceElement) elements.add(enclosing);
    if (element is PropertyAccessorElement) {
      elements.add(element.variable);
    }
    elements.add(element);
  }

  @override
  void visitNamedType(NamedType node) {
    _add(node.element);
    final String? prefix = node.importPrefix?.name.lexeme;
    if (prefix != null) prefixes.add(prefix);
    super.visitNamedType(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element is PrefixElement) {
      prefixes.add(element.name ?? '');
    } else {
      _add(element);
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _add(node.constructorName.element?.enclosingElement);
    super.visitInstanceCreationExpression(node);
  }
}
