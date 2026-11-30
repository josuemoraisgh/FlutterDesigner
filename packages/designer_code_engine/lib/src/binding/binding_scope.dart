import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/dart/element/type_system.dart';

import '../analysis/flutter_types.dart';

/// Where a value visible at a position comes from.
enum ValueOrigin {
  /// Local variable, builder/loop variable or function parameter.
  local,

  /// Member of the enclosing class (`_count` of a `State`).
  member,

  /// Field of the widget of a `State` (`widget.title`).
  widget,

  /// Top-level declaration of the library.
  library,
}

/// A value Dart code can reference at a position: `count`, `widget.cliente`,
/// `context`.
class ScopeValue {
  const ScopeValue(this.expression, this.type, this.origin);

  final String expression;
  final DartType type;
  final ValueOrigin origin;
}

/// What code written at one position of a build method can reference
/// (locals, parameters including builder and loop variables, members of the
/// enclosing class, the widget of a `State`, top-level declarations), plus
/// the handles state management needs (`BuildContext`, `WidgetRef`).
///
/// Read-only and computed from the resolved AST, so it reflects exactly what
/// the analyzer will accept after an edit.
class BindingScope {
  BindingScope._({
    required this.unit,
    required this.values,
    required this.enclosingClass,
    required this.isStatic,
    required this.ancestors,
  });

  factory BindingScope.at(AstNode node, ResolvedUnitResult unit) {
    final _Collector collector = _Collector();
    final List<AstNode> ancestors = <AstNode>[];
    AstNode child = node;
    AstNode? current = node.parent;
    bool isStatic = false;
    while (current != null) {
      ancestors.add(current);
      switch (current) {
        case Block():
          for (final Statement statement in current.statements) {
            if (identical(statement, child)) break;
            if (statement is VariableDeclarationStatement) collector.variables(statement.variables, ValueOrigin.local);
          }
        case FunctionExpression():
          collector.parameters(current.parameters);
        case MethodDeclaration():
          collector.parameters(current.parameters);
          isStatic = isStatic || current.isStatic;
        case FieldDeclaration():
          isStatic = isStatic || current.isStatic;
        case ForElement() when identical(child, current.body):
          collector.loopParts(current.forLoopParts);
        case ForStatement() when identical(child, current.body):
          collector.loopParts(current.forLoopParts);
        case FunctionDeclaration() when current.parent is CompilationUnit:
          isStatic = true;
        default:
          break;
      }
      child = current;
      current = current.parent;
    }
    final ClassDeclaration? declaration = node.thisOrAncestorOfType<ClassDeclaration>();
    final InterfaceElement? enclosing = declaration?.declaredFragment?.element;
    final LibraryElement library = unit.libraryElement;
    if (enclosing != null && !isStatic) collector.members(enclosing, library);
    for (final TopLevelVariableElement variable in library.topLevelVariables) {
      final String? name = variable.name;
      if (name != null) collector.add(name, variable.type, ValueOrigin.library);
    }
    return BindingScope._(
      unit: unit,
      values: List<ScopeValue>.unmodifiable(collector.values),
      enclosingClass: enclosing,
      isStatic: isStatic,
      ancestors: List<AstNode>.unmodifiable(ancestors),
    );
  }

  final ResolvedUnitResult unit;

  /// Visible values, nearest first.
  final List<ScopeValue> values;

  /// Class whose code contains the position (null for top-level code).
  final InterfaceElement? enclosingClass;

  /// The position is in a static or top-level context (no `this`).
  final bool isStatic;

  /// AST ancestors of the position, innermost first.
  final List<AstNode> ancestors;

  TypeSystem get typeSystem => unit.typeSystem;
  LibraryElement get library => unit.libraryElement;

  /// `package:<name>/` of the edited library (project code).
  late final String? projectPackagePrefix = () {
    final RegExpMatch? match = RegExp(r'^package:([^/]+)/').firstMatch(library.uri.toString());
    return match == null ? null : 'package:${match.group(1)}/';
  }();

  /// Whether [element] is declared by the project (not a dependency).
  bool isProjectElement(Element element) {
    final String? uri = element.library?.uri.toString();
    if (uri == null) return false;
    final String? prefix = projectPackagePrefix;
    return prefix != null ? uri.startsWith(prefix) : uri.startsWith('file:');
  }

  /// The enclosing class is a `State<W>`: W, else null.
  InterfaceType? get stateWidgetType {
    final InterfaceElement? cls = enclosingClass;
    if (cls == null) return null;
    final InterfaceType? state = FlutterTypes.asSupertype(cls.thisType, FlutterTypes.state);
    final DartType? widget = state == null || state.typeArguments.isEmpty ? null : state.typeArguments.first;
    return widget is InterfaceType ? widget : null;
  }

  /// The nearest value whose type is [ref] (or a subtype), e.g. the
  /// `BuildContext context` parameter; null when none is visible.
  String? handle(ClassRef ref) {
    for (final ScopeValue value in values) {
      if (FlutterTypes.isSubtypeOf(value.type, ref)) return value.expression;
    }
    return null;
  }

  /// A `BuildContext` usable here (`context`), or null.
  String? get buildContext => handle(FlutterTypes.buildContext);

  /// [base], or `base2`, `base3`… when [base] is already visible.
  String freshName(String base) {
    final Set<String> taken = <String>{for (final ScopeValue v in values) v.expression};
    String name = base;
    for (int n = 2; taken.contains(name); n++) {
      name = '$base$n';
    }
    return name;
  }
}

class _Collector {
  final List<ScopeValue> values = <ScopeValue>[];
  final Set<String> _seen = <String>{};

  void add(String name, DartType? type, ValueOrigin origin) {
    if (type == null || name.isEmpty || name == '_') return;
    // Inner declarations shadow outer ones: the first one wins.
    if (_seen.add(name)) values.add(ScopeValue(name, type, origin));
  }

  void variables(VariableDeclarationList list, ValueOrigin origin) {
    for (final VariableDeclaration v in list.variables) {
      add(v.name.lexeme, v.declaredFragment?.element.type, origin);
    }
  }

  void parameters(FormalParameterList? list) {
    for (final FormalParameter p in list?.parameters ?? const <FormalParameter>[]) {
      final String? name = p.name?.lexeme;
      if (name != null) add(name, p.declaredFragment?.element.type, ValueOrigin.local);
    }
  }

  void loopParts(ForLoopParts parts) {
    switch (parts) {
      case ForEachPartsWithDeclaration():
        add(parts.loopVariable.name.lexeme, parts.loopVariable.declaredFragment?.element.type, ValueOrigin.local);
      case ForPartsWithDeclarations():
        variables(parts.variables, ValueOrigin.local);
      default:
        break;
    }
  }

  /// Instance getters (fields included) of [cls] and of its project
  /// superclasses; `context`/`ref`/`widget` handles of framework base classes.
  void members(InterfaceElement cls, LibraryElement library) {
    final InterfaceType self = cls.thisType;
    for (final InterfaceType type in <InterfaceType>[self, ...self.allSupertypes]) {
      final bool sameLibrary = type.element.library == library;
      final bool project = sameLibrary || _sameProject(type.element.library, library);
      if (!project) continue;
      for (final GetterElement getter in type.getters) {
        final String? name = getter.name;
        if (name == null || getter.isStatic) continue;
        if (name.startsWith('_') && !sameLibrary) continue;
        add(name, getter.returnType, ValueOrigin.member);
      }
    }
    // Framework handles: State.context, ConsumerState.ref, State.widget.
    for (final String handle in const <String>['context', 'ref']) {
      final GetterElement? getter = self.lookUpGetter(handle, library);
      if (getter != null && !getter.isStatic) add(handle, getter.returnType, ValueOrigin.member);
    }
    final InterfaceType? state = FlutterTypes.asSupertype(self, FlutterTypes.state);
    final DartType? widget = state == null || state.typeArguments.isEmpty ? null : state.typeArguments.first;
    if (widget is InterfaceType) {
      for (final InterfaceType type in <InterfaceType>[widget, ...widget.allSupertypes]) {
        if (!_sameProject(type.element.library, library)) continue;
        for (final GetterElement getter in type.getters) {
          final String? name = getter.name;
          if (name == null || getter.isStatic || (name.startsWith('_') && type.element.library != library)) continue;
          add('widget.$name', getter.returnType, ValueOrigin.widget);
        }
      }
    }
  }

  static bool _sameProject(LibraryElement a, LibraryElement b) {
    String? packageOf(LibraryElement l) => RegExp(r'^package:([^/]+)/').firstMatch(l.uri.toString())?.group(1);
    final String? pa = packageOf(a);
    return pa != null && pa == packageOf(b);
  }
}
