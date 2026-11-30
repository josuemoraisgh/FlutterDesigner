import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../binding/inference/state_apis.dart';
import '../registry/template_builder.dart';

/// Something a component reads from its surroundings that an isolated host
/// does not provide by itself (§29): `context.watch<CartModel>()` needs a
/// `CartModel` registered above it; `ref.watch(p)` needs the package's scope.
class ComponentRequirement {
  const ComponentRequirement({required this.type, required this.via, required this.package});

  /// Required type (`CartModel`), or the handle for scoped keys (`WidgetRef`).
  final String type;

  /// How the component reads it (`context.watch<T>()`).
  final String via;

  /// Package of the lookup API (where the registration widget comes from).
  final String package;

  Map<String, Object?> toJson() => <String, Object?>{'type': type, 'via': via, 'package': package};
}

/// Finds the dependency lookups in a component's own code (its class and,
/// for a StatefulWidget, its State), matching the lookup APIs the designer
/// deduced from the project's packages ([StateApis]) — no package names.
abstract final class ComponentRequirements {
  static List<ComponentRequirement> of(CompilationUnit unit, InterfaceElement component, StateApis apis) {
    final List<ClassDeclaration> owners = <ClassDeclaration>[
      for (final CompilationUnitMember m in unit.declarations)
        if (m is ClassDeclaration && _ownedBy(m, component)) m,
    ];
    final _LookupVisitor visitor = _LookupVisitor(apis);
    for (final ClassDeclaration owner in owners) {
      owner.accept(visitor);
    }
    return visitor.found.values.toList();
  }

  static bool _ownedBy(ClassDeclaration declaration, InterfaceElement component) {
    final Element? element = declaration.declaredFragment?.element;
    if (element == component) return true;
    final InterfaceType? state = element is InterfaceElement ? element.supertype : null;
    return state != null &&
        state.element.name == 'State' &&
        state.typeArguments.length == 1 &&
        state.typeArguments.single is InterfaceType &&
        (state.typeArguments.single as InterfaceType).element == component;
  }
}

class _LookupVisitor extends RecursiveAstVisitor<void> {
  _LookupVisitor(this.apis);

  final StateApis apis;
  final Map<String, ComponentRequirement> found = <String, ComponentRequirement>{};

  @override
  void visitMethodInvocation(MethodInvocation node) {
    super.visitMethodInvocation(node);
    final Element? element = node.methodName.element;
    if (element is! ExecutableElement) return;
    final String library = element.library.uri.toString();
    final String name = node.methodName.name;
    for (final TypeLookup lookup in <TypeLookup>[...apis.contextLookups, ...apis.globalLookups]) {
      if (lookup.library != library || lookup.name != name) continue;
      final List<DartType>? args = node.typeArgumentTypes;
      if (args == null || args.length != 1 || args.single is! InterfaceType) return;
      final String type = args.single.getDisplayString();
      found.putIfAbsent('$type|${lookup.package}', () => ComponentRequirement(type: type, via: TemplateRenderer.display(lookup.template).replaceAll('{T}', type).replaceAll('{context}', 'context'), package: lookup.package));
      return;
    }
    final Element? owner = element.enclosingElement;
    for (final KeyLookup lookup in apis.keyLookups) {
      if (owner != lookup.handle || lookup.method != name) continue;
      final String handle = lookup.handle.name ?? 'handle';
      found.putIfAbsent('$handle|${lookup.package}', () => ComponentRequirement(type: handle, via: '${node.target ?? handle}.$name(…)', package: lookup.package));
      return;
    }
  }
}
