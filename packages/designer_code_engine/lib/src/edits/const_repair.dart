import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';

import 'text_edit.dart';

/// Repairs `const` contexts invalidated by an edit, the way a developer would:
///
///     const Padding(padding: EdgeInsets.all(8), child: Text('Hi'))
///     // padding := EdgeInsets.all(spacing)   (not const)
///     Padding(padding: EdgeInsets.all(spacing), child: const Text('Hi'))
///
/// Step 1 removes the explicit `const` keywords whose context contains the
/// errors; step 2 (after re-resolution) re-adds `const` to the topmost
/// sub-expressions that can still be const.
abstract final class ConstRepair {
  static bool isConstError(Diagnostic d) {
    final String code = d.diagnosticCode.lowerCaseName;
    return code.startsWith('const_') ||
        code.startsWith('non_constant_') ||
        code.contains('invalid_constant') ||
        code.contains('const_eval') ||
        code.contains('constant_value');
  }

  /// Edits removing the responsible `const` keywords, plus the offsets (in
  /// the *repaired* text) of the nodes that lost them. Null when a const
  /// context cannot be removed (e.g. a `const` variable or a default value).
  static (List<TextEdit>, List<int>)? removeConst(ResolvedUnitResult unit, List<Diagnostic> errors) {
    final Map<int, Token> keywords = <int, Token>{};
    final List<AstNode> owners = <AstNode>[];
    for (final Diagnostic error in errors) {
      final AstNode? at = _NodeAt.find(unit.unit, error.offset);
      if (at == null) return null;
      bool found = false;
      for (AstNode? n = at; n != null; n = n.parent) {
        final Token? keyword = _explicitConst(n);
        if (keyword != null) {
          if (!keywords.containsKey(keyword.offset)) owners.add(n);
          keywords[keyword.offset] = keyword;
          found = true;
        }
        if (n is VariableDeclarationList && n.isConst) return null;
        if (n is FormalParameter || n is Annotation || n is SwitchCase || n is ConstantPattern) return null;
      }
      if (!found) return null;
    }
    final List<TextEdit> edits = <TextEdit>[
      for (final Token k in keywords.values) TextEdit(k.offset, k.next!.offset - k.offset, ''),
    ];
    final List<int> mapped = <int>[for (final AstNode n in owners) TextEdits.mapOffset(edits, n.offset, stickToStart: true)];
    return (edits, mapped);
  }

  /// After [removeConst] was applied and the text re-resolved: adds `const`
  /// to the topmost const-capable sub-expressions of the former owners.
  static List<TextEdit> restoreConst(ResolvedUnitResult unit, List<int> ownerOffsets) {
    final List<TextEdit> edits = <TextEdit>[];
    final Set<int> owners = ownerOffsets.toSet();
    final _Collector collector = _Collector();
    unit.unit.accept(collector);
    for (final Expression owner in collector.expressions.where((Expression e) => owners.contains(e.offset))) {
      for (final Expression child in _children(owner)) {
        _addConst(child, edits);
      }
    }
    // Deduplicate nested owners.
    final Map<int, TextEdit> unique = <int, TextEdit>{for (final TextEdit e in edits) e.offset: e};
    return unique.values.toList();
  }

  static void _addConst(Expression expression, List<TextEdit> edits) {
    final Expression e = expression.unParenthesized;
    if (e is! InstanceCreationExpression && e is! ListLiteral && e is! SetOrMapLiteral) return;
    if (_explicitConst(e) != null || e.inConstantContext) return;
    if (e.canBeConst) {
      edits.add(TextEdit.insert(e.offset, 'const '));
      return;
    }
    for (final Expression child in _children(e)) {
      _addConst(child, edits);
    }
  }

  static Iterable<Expression> _children(Expression e) sync* {
    if (e is InstanceCreationExpression) {
      for (final Argument a in e.argumentList.arguments) {
        yield a is NamedArgument ? a.argumentExpression : a as Expression;
      }
    } else if (e is TypedLiteral) {
      final NodeList<CollectionElement> elements = e is ListLiteral ? e.elements : (e as SetOrMapLiteral).elements;
      for (final CollectionElement element in elements) {
        if (element is Expression) yield element;
      }
    }
  }

  static Token? _explicitConst(AstNode node) {
    if (node is InstanceCreationExpression && node.keyword?.lexeme == 'const') return node.keyword;
    if (node is TypedLiteral) return node.constKeyword;
    return null;
  }
}

class _Collector extends RecursiveAstVisitor<void> {
  final List<Expression> expressions = <Expression>[];

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    expressions.add(node);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitListLiteral(ListLiteral node) {
    expressions.add(node);
    super.visitListLiteral(node);
  }
}

/// Finds the innermost node covering an offset.
class _NodeAt extends GeneralizingAstVisitor<void> {
  _NodeAt(this.offset);

  final int offset;
  AstNode? found;

  static AstNode? find(CompilationUnit unit, int offset) {
    final _NodeAt visitor = _NodeAt(offset);
    unit.accept(visitor);
    return visitor.found;
  }

  @override
  void visitNode(AstNode node) {
    if (node.offset <= offset && offset < node.end) {
      found = node;
      super.visitNode(node);
    } else if (node.offset > offset) {
      return;
    } else {
      super.visitNode(node);
    }
  }
}
