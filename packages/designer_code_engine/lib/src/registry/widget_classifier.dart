import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../analysis/flutter_types.dart';

/// What role a widget class plays (§5), decided from its type hierarchy,
/// constructor shape and — for project widgets — what its `build` returns.
enum WidgetKind {
  /// A visual component (Stateless/Stateful): palette, preview, run.
  component,

  /// A full screen (its build returns a Scaffold): previewed without an
  /// extra Scaffold.
  screen,

  /// Layout: render-object widgets with children, parent-data widgets.
  layout,

  /// Provides data down the tree (InheritedWidget, ProxyWidget).
  structural,

  /// Wiring rather than UI: provider-shaped (`create:`/`value:` + child) or
  /// a builder-only wrapper (`Observer(builder: …)`).
  infrastructure,

  /// Custom render objects and other low-level widgets.
  advanced;

  /// Kinds shown in the palette's main lists (others under "Advanced").
  bool get forPalette => this == component || this == screen || this == layout;
}

abstract final class WidgetClassifier {
  static const String _framework = 'package:flutter/src/widgets/framework.dart';
  static const ClassRef _inherited = ClassRef(_framework, 'InheritedWidget');
  static const ClassRef _proxy = ClassRef(_framework, 'ProxyWidget');
  static const ClassRef _parentData = ClassRef(_framework, 'ParentDataWidget');
  static const ClassRef _renderObject = ClassRef(_framework, 'RenderObjectWidget');
  static const ClassRef _singleChild = ClassRef(_framework, 'SingleChildRenderObjectWidget');
  static const ClassRef _multiChild = ClassRef(_framework, 'MultiChildRenderObjectWidget');
  static const ClassRef _stateless = ClassRef(_framework, 'StatelessWidget');
  static const ClassRef _stateful = ClassRef(_framework, 'StatefulWidget');

  static WidgetKind classify(InterfaceElement element, ConstructorElement? constructor, {bool returnsScaffold = false}) {
    final InterfaceType type = element.thisType;
    if (FlutterTypes.isSubtypeOf(type, _parentData)) return WidgetKind.layout;
    if (FlutterTypes.isSubtypeOf(type, _inherited) || FlutterTypes.isSubtypeOf(type, _proxy)) return WidgetKind.structural;
    if (FlutterTypes.isSubtypeOf(type, _multiChild) || FlutterTypes.isSubtypeOf(type, _singleChild)) return WidgetKind.layout;
    if (FlutterTypes.isSubtypeOf(type, _renderObject)) return WidgetKind.advanced;
    if (constructor != null && _infrastructureShaped(constructor)) return WidgetKind.infrastructure;
    if (FlutterTypes.isSubtypeOf(type, _stateless) || FlutterTypes.isSubtypeOf(type, _stateful)) {
      return returnsScaffold ? WidgetKind.screen : WidgetKind.component;
    }
    return WidgetKind.advanced;
  }

  /// Provider-shaped (`create:`/`value:` with a `child`) or a builder-only
  /// wrapper: wiring, not visual content.
  static bool _infrastructureShaped(ConstructorElement constructor) {
    final List<FormalParameterElement> parameters = constructor.formalParameters;
    final Set<String> names = <String>{for (final FormalParameterElement p in parameters) if (p.name != null) p.name!};
    if ((names.contains('create') || names.contains('value')) && names.contains('child')) return true;
    final List<FormalParameterElement> required = <FormalParameterElement>[for (final p in parameters) if (p.isRequired) p];
    if (required.length == 1) {
      final DartType t = required.single.type;
      if (t is FunctionType && FlutterTypes.isWidget(t.returnType) && t.formalParameters.length <= 1 && (required.single.name == 'builder' || !required.single.isNamed)) {
        return t.formalParameters.isEmpty || FlutterTypes.isExactly(t.formalParameters.single.type, FlutterTypes.buildContext);
      }
    }
    return false;
  }

  /// Whether the class (or its State, for a StatefulWidget) builds a
  /// `Scaffold`/`CupertinoPageScaffold` at the root — a screen. Syntactic,
  /// from the parsed unit; the class name suffix is a fallback hint.
  static bool returnsScaffold(String className, CompilationUnit unit) {
    final List<String> owners = <String>[className, '_${className}State', '${className}State'];
    for (final CompilationUnitMember member in unit.declarations) {
      if (member is! ClassDeclaration) continue;
      final String name = member.namePart.typeName.lexeme;
      final bool isOwner = owners.contains(name) || _statefulStateFor(member, className);
      if (!isOwner) continue;
      for (final ClassMember m in member.body.members) {
        if (m is MethodDeclaration && m.name.lexeme == 'build' && _rootIsScaffold(m.body)) return true;
      }
    }
    return RegExp(r'(Page|Screen)$').hasMatch(className);
  }

  static bool _statefulStateFor(ClassDeclaration declaration, String widget) {
    final NamedType? superclass = declaration.extendsClause?.superclass;
    if (superclass == null || superclass.name.lexeme != 'State') return false;
    final List<TypeAnnotation>? args = superclass.typeArguments?.arguments;
    return args != null && args.length == 1 && args.single is NamedType && (args.single as NamedType).name.lexeme == widget;
  }

  static bool _rootIsScaffold(FunctionBody body) {
    Expression? returned;
    if (body is ExpressionFunctionBody) {
      returned = body.expression;
    } else if (body is BlockFunctionBody) {
      for (final Statement s in body.block.statements.reversed) {
        if (s is ReturnStatement) {
          returned = s.expression;
          break;
        }
      }
    }
    final Expression? e = returned?.unParenthesized;
    final String? name = switch (e) {
      InstanceCreationExpression() => e.constructorName.type.name.lexeme,
      MethodInvocation() when e.target == null => e.methodName.name,
      _ => null,
    };
    return name == 'Scaffold' || name == 'CupertinoPageScaffold';
  }

  /// `[ClienteCard, BaseCard, StatelessWidget]`: the chain up to the
  /// framework class, for the index (§4, §8).
  static List<String> inheritance(InterfaceElement element) {
    final List<String> chain = <String>[];
    InterfaceType? current = element.supertype;
    while (current != null && chain.length < 12) {
      final String name = current.element.name ?? '?';
      chain.add(name);
      if (current.element.library.uri.toString().startsWith('package:flutter/')) break;
      current = current.element.supertype;
    }
    return chain;
  }
}
