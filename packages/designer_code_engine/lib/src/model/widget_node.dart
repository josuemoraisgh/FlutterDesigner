import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../analysis/flutter_types.dart';

/// How a source widget expression relates to runtime instances.
enum NodeKind {
  /// One expression, one runtime widget: fully editable.
  static,

  /// Static, but only present under a condition (`if`, `?:`).
  conditional,

  /// A template producing 0..N runtime widgets (`for`, builders, `.map`).
  /// Property edits apply to every instance; structural edits are limited.
  generated,
}

/// A widget constructor call in source (`Padding(...)`, `const Text('a')`,
/// `ListView.builder(...)`).
class WidgetNode {
  WidgetNode(this.expression);

  final InstanceCreationExpression expression;

  ConstructorElement? get constructor => expression.constructorName.element;

  InterfaceElement? get classElement => constructor?.enclosingElement;

  /// Class name as written (without import prefix).
  String get className => expression.constructorName.type.name.lexeme;

  String? get importPrefix => expression.constructorName.type.importPrefix?.name.lexeme;

  String? get namedConstructor => expression.constructorName.name?.name;

  String get displayName => namedConstructor == null ? className : '$className.$namedConstructor';

  ArgumentList get arguments => expression.argumentList;

  int get offset => expression.offset;
  int get end => expression.end;
  int get length => expression.length;

  /// Offset of the constructor name: what `CreationLocation` points at.
  int get creationOffset => expression.constructorName.offset;

  /// Whether the expression is const (explicitly or by context).
  bool get isConst => expression.isConst;

  bool get hasExplicitConst => expression.keyword?.lexeme == 'const';

  List<FormalParameterElement> get parameters => constructor?.formalParameters ?? const <FormalParameterElement>[];

  FormalParameterElement? parameter(String name) {
    for (final FormalParameterElement p in parameters) {
      if (p.name == name) return p;
    }
    return null;
  }

  NamedArgument? namedArgument(String name) {
    for (final Argument argument in arguments.arguments) {
      if (argument is NamedArgument && argument.name.lexeme == name) return argument;
    }
    return null;
  }

  List<Expression> get positionalArguments => arguments.arguments.whereType<Expression>().toList();

  /// The argument expression bound to [parameter] (named or positional).
  Expression? argumentFor(FormalParameterElement parameter) {
    if (parameter.isNamed) return namedArgument(parameter.name ?? '')?.argumentExpression;
    final List<FormalParameterElement> positional = parameters.where((FormalParameterElement p) => p.isPositional).toList();
    final int index = positional.indexOf(parameter);
    final List<Expression> positionalArgs = positionalArguments;
    return index >= 0 && index < positionalArgs.length ? positionalArgs[index] : null;
  }

  ParentLink get parentLink => ParentLink.of(expression);

  @override
  String toString() => 'WidgetNode($displayName@$offset)';
}

/// Where a widget expression sits: which parent widget/slot/list holds it,
/// or which declaration it is the root of.
class ParentLink {
  ParentLink._({
    this.owner,
    this.slot,
    this.argument,
    this.list,
    this.listEntry,
    this.declaration,
    this.kind = NodeKind.static,
    this.builderSlot = false,
  });

  /// Walks up from [expression] through transparent syntax (parentheses,
  /// conditionals, collection `if`/`for`/spread, builder closures, `.map`).
  factory ParentLink.of(Expression expression) {
    AstNode child = expression;
    AstNode? parent = expression.parent;
    NodeKind kind = NodeKind.static;
    ListLiteral? list;
    CollectionElement? listEntry;
    bool insideFunction = false;

    NodeKind worst(NodeKind a, NodeKind b) => a.index >= b.index ? a : b;

    while (parent != null) {
      switch (parent) {
        case ParenthesizedExpression():
          break;
        case ConditionalExpression():
          kind = worst(kind, NodeKind.conditional);
        case IfElement():
          kind = worst(kind, NodeKind.conditional);
        case ForElement():
        case SpreadElement():
          kind = NodeKind.generated;
        case ListLiteral():
          if (list == null) {
            list = parent;
            listEntry = child as CollectionElement;
          }
        case NamedArgument():
          final AstNode? args = parent.parent;
          final AstNode? owner = args?.parent;
          if (owner is InstanceCreationExpression && FlutterTypes.isWidget(owner.staticType)) {
            return ParentLink._(
              owner: owner,
              slot: parent.name.lexeme,
              argument: parent,
              list: list,
              listEntry: listEntry,
              kind: insideFunction ? NodeKind.generated : kind,
              builderSlot: insideFunction,
            );
          }
          if (owner is MethodInvocation || owner is FunctionExpressionInvocation) {
            kind = NodeKind.generated; // e.g. List.generate(n, (i) => ...)
          } else {
            return ParentLink._(kind: kind);
          }
        case ArgumentList():
          final AstNode? owner = parent.parent;
          if (owner is InstanceCreationExpression && FlutterTypes.isWidget(owner.staticType) && child is Expression) {
            return ParentLink._(
              owner: owner,
              slot: child.correspondingParameter?.name,
              argument: child,
              list: list,
              listEntry: listEntry,
              kind: insideFunction ? NodeKind.generated : kind,
              builderSlot: insideFunction,
            );
          }
          kind = NodeKind.generated; // .map((e) => ...), List.generate, helpers
        case FunctionExpression():
          // A closure inside the build: builder callbacks, map lambdas.
          if (parent.parent is! FunctionDeclaration) insideFunction = true;
        case ReturnStatement():
        case ExpressionFunctionBody():
        case BlockFunctionBody():
        case Block():
        case MethodInvocation():
        case PropertyAccess():
        case AwaitExpression():
        case AsExpression():
        case CascadeExpression():
          break;
        case MethodDeclaration():
          return ParentLink._(declaration: parent, kind: insideFunction ? NodeKind.generated : kind);
        case FunctionDeclaration():
          return ParentLink._(declaration: parent, kind: insideFunction ? NodeKind.generated : kind);
        case VariableDeclaration():
          return ParentLink._(declaration: parent, kind: kind);
        default:
          return ParentLink._(kind: kind);
      }
      child = parent;
      parent = parent.parent;
    }
    return ParentLink._(kind: kind);
  }

  /// Parent widget constructor call, if the node is passed to one.
  final InstanceCreationExpression? owner;

  /// Parameter name of [owner] receiving the node (`child`, `children`, `body`…).
  final String? slot;

  /// The argument of [owner] holding the node ([NamedArgument] for named
  /// slots, the expression itself for positional ones).
  final Argument? argument;

  /// Children list literal containing the node, if any.
  final ListLiteral? list;

  /// Direct element of [list] containing the node (the node itself, or an
  /// enclosing `if`/`for`/spread element).
  final CollectionElement? listEntry;

  /// Enclosing method/function/variable when the node is a root expression.
  final Declaration? declaration;

  final NodeKind kind;

  /// The node lives inside a builder closure passed to [owner].
  final bool builderSlot;

  bool get isRoot => owner == null;

  /// The node is a plain element of a children list (not wrapped in if/for).
  bool isDirectListElement(Expression node) => listEntry != null && identical(_unparen(listEntry!), node);

  static AstNode _unparen(AstNode node) => node is ParenthesizedExpression ? node.unParenthesized : node;
}

/// Finds widget constructor calls in a resolved unit.
class NodeLocator {
  NodeLocator(this.unit);

  final CompilationUnit unit;

  late final List<InstanceCreationExpression> _creations = () {
    final _CreationCollector collector = _CreationCollector();
    unit.accept(collector);
    return collector.found;
  }();

  /// All widget constructor calls, in source order.
  List<WidgetNode> get widgets => <WidgetNode>[
    for (final InstanceCreationExpression e in _creations)
      if (FlutterTypes.isWidget(e.staticType)) WidgetNode(e),
  ];

  /// Widget created exactly at [offset]: the constructor name start (what the
  /// runtime's creation location reports) or the `const`/`new` keyword.
  WidgetNode? atCreationOffset(int offset) {
    for (final InstanceCreationExpression e in _creations) {
      if (e.constructorName.offset == offset || e.offset == offset || e.constructorName.type.name.offset == offset) {
        if (FlutterTypes.isWidget(e.staticType)) return WidgetNode(e);
      }
    }
    return null;
  }

  /// Innermost widget constructor call whose range contains [offset].
  WidgetNode? enclosing(int offset) {
    InstanceCreationExpression? best;
    for (final InstanceCreationExpression e in _creations) {
      if (e.offset <= offset && offset <= e.end && FlutterTypes.isWidget(e.staticType)) {
        if (best == null || e.length < best.length) best = e;
      }
    }
    return best == null ? null : WidgetNode(best);
  }

  /// The widget expression whose range is exactly [offset, end).
  WidgetNode? exact(int offset, int end) {
    for (final InstanceCreationExpression e in _creations) {
      if (e.offset == offset && e.end == end) return WidgetNode(e);
    }
    return null;
  }

  /// Nearest widget node containing [node] (excluding itself).
  WidgetNode? enclosingWidgetOf(AstNode node) {
    AstNode? current = node.parent;
    while (current != null) {
      if (current is InstanceCreationExpression && FlutterTypes.isWidget(current.staticType)) {
        return WidgetNode(current);
      }
      current = current.parent;
    }
    return null;
  }
}

class _CreationCollector extends RecursiveAstVisitor<void> {
  final List<InstanceCreationExpression> found = <InstanceCreationExpression>[];

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    found.add(node);
    super.visitInstanceCreationExpression(node);
  }
}

/// Convenience: the static type of a parameter with type parameters applied.
DartType parameterType(FormalParameterElement parameter) => parameter.type;
