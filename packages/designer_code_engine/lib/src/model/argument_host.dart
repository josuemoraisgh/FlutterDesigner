import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/scope.dart';
import 'package:analyzer/dart/element/type.dart';

import '../analysis/flutter_types.dart';

/// Something whose arguments the property editor can edit: a constructor
/// call (`TextStyle(fontSize: 12)`) or a `copyWith` call
/// (`theme.textTheme.bodyLarge?.copyWith(color: …)`).
///
/// Lets nested editing (TextStyle inside Text, BoxDecoration inside
/// Container…) reuse exactly the same argument logic as widgets.
class ArgumentHost {
  ArgumentHost._(this.node, this.arguments, this.parameters, {required this.isConst, required this.typeName});

  factory ArgumentHost.creation(InstanceCreationExpression e) => ArgumentHost._(
    e,
    e.argumentList,
    e.constructorName.element?.formalParameters ?? const <FormalParameterElement>[],
    isConst: e.isConst,
    typeName: e.constructorName.type.name.lexeme,
  );

  factory ArgumentHost.invocation(MethodInvocation m) {
    final Element? element = m.methodName.element;
    return ArgumentHost._(
      m,
      m.argumentList,
      element is ExecutableElement ? element.formalParameters : const <FormalParameterElement>[],
      isConst: false,
      typeName: m.staticType is InterfaceType ? (m.staticType! as InterfaceType).element.name ?? '?' : '?',
    );
  }

  /// Host for an argument expression, when it is an editable object.
  static ArgumentHost? of(Expression expression) {
    final Expression e = expression.unParenthesized;
    if (e is InstanceCreationExpression && !FlutterTypes.isWidget(e.staticType)) return ArgumentHost.creation(e);
    if (e is MethodInvocation && e.methodName.name == 'copyWith') return ArgumentHost.invocation(e);
    return null;
  }

  final Expression node;
  final ArgumentList arguments;
  final List<FormalParameterElement> parameters;
  final bool isConst;
  final String typeName;

  FormalParameterElement? parameter(String name) {
    for (final FormalParameterElement p in parameters) {
      if (p.name == name) return p;
    }
    return null;
  }

  NamedArgument? named(String name) {
    for (final Argument a in arguments.arguments) {
      if (a is NamedArgument && a.name.lexeme == name) return a;
    }
    return null;
  }

  Expression? argumentFor(FormalParameterElement parameter) {
    if (parameter.isNamed) return named(parameter.name ?? '')?.argumentExpression;
    final List<FormalParameterElement> positional = parameters.where((FormalParameterElement p) => p.isPositional).toList();
    final int index = positional.indexOf(parameter);
    final List<Expression> args = arguments.arguments.whereType<Expression>().toList();
    return index >= 0 && index < args.length ? args[index] : null;
  }
}

/// Value classes edited as nested property groups in the property editor.
///
/// Data-driven (open/closed): add a class name to [editable] to make it
/// editable; abstract parameter types map to the concrete class a developer
/// would instantiate ([concreteFor]).
abstract final class CompositeTypes {
  static const Set<String> editable = <String>{
    'TextStyle',
    'StrutStyle',
    'BoxDecoration',
    'ShapeDecoration',
    'InputDecoration',
    'BorderSide',
    'Border',
    'RoundedRectangleBorder',
    'StadiumBorder',
    'CircleBorder',
    'OutlineInputBorder',
    'UnderlineInputBorder',
    'BoxShadow',
    'Offset',
    'Size',
  };

  static const Map<String, String> concreteFor = <String, String>{
    'Decoration': 'BoxDecoration',
    'ShapeBorder': 'RoundedRectangleBorder',
    'OutlinedBorder': 'RoundedRectangleBorder',
    'InputBorder': 'OutlineInputBorder',
    'BoxBorder': 'Border',
  };

  /// Whether values of [element] are edited as an object (a property per
  /// constructor parameter). Beyond the curated SDK list, any *value class*
  /// qualifies — from the project or any package: concrete, not a widget,
  /// a public constructor with named parameters and no required positional
  /// one, `const` or `@immutable`; never a resource (Listenable, `dispose()`),
  /// which must not be created inside `build`.
  static bool isEditable(InterfaceElement element) {
    if (editable.contains(element.name)) return true;
    if (element is! ClassElement || element.isAbstract || element.isSealed) return false;
    if (element.library.uri.toString().startsWith('dart:') || FlutterTypes.isWidgetElement(element)) return false;
    final ConstructorElement? constructor = element.unnamedConstructor;
    if (constructor == null || !constructor.isPublic) return false;
    final List<FormalParameterElement> parameters = constructor.formalParameters;
    if (!parameters.any((FormalParameterElement p) => p.isNamed) || parameters.any((FormalParameterElement p) => p.isRequiredPositional)) {
      return false;
    }
    final bool value = constructor.isConst ||
        element.metadata.hasImmutable ||
        element.allSupertypes.any((InterfaceType t) => t.element.metadata.hasImmutable);
    if (!value) return false;
    final bool resource = FlutterTypes.isSubtypeOf(element.thisType, _listenable) || element.thisType.getMethod('dispose') != null ||
        element.allSupertypes.any((InterfaceType t) => t.getMethod('dispose') != null);
    return !resource;
  }

  static const ClassRef _listenable = ClassRef.movable(
    'package:flutter/src/foundation/change_notifier.dart',
    'Listenable',
    alsoIn: <String>['package:listen/'],
  );

  /// Concrete class to instantiate for a parameter of [type] in [unit], or
  /// null when the type is not an editable composite.
  static InterfaceElement? concreteClass(DartType type, ResolvedUnitResult unit) {
    if (type is! InterfaceType) return null;
    final InterfaceElement element = type.element;
    final String? name = element.name;
    if (name == null) return null;
    final String concrete = concreteFor[name] ?? name;
    if (concrete == name && isEditable(element)) return element;
    if (!editable.contains(concrete)) return null;
    if (concrete == name && element is ClassElement && !element.isAbstract) return element;
    final ScopeLookupResult lookup = unit.libraryFragment.scope.lookup(concrete);
    final Element? found = lookup.getter;
    return found is InterfaceElement ? found : null;
  }

  /// The `copyWith` method of [type], when it has one (TextStyle, ThemeData…).
  static MethodElement? copyWithOf(DartType? type) {
    if (type is! InterfaceType) return null;
    return type.element.getMethod('copyWith');
  }
}
