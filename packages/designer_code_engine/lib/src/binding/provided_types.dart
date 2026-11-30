import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:path/path.dart' as p;

import '../analysis/flutter_types.dart';
import '../project/project_info.dart';
import 'inference/package_graph.dart';

/// Types the app registers with its dependencies — what a lookup such as
/// `context.read<T>()`, `inject<T>()`, `GetIt.I.get<T>()` can return. Found
/// by the *shape* of the API used, for any third-party package:
///
///  * generic widgets taking `create:`/`value:` (`Provider<AuthService>(…)`,
///    `ChangeNotifierProvider(create: (_) => Cart())`, `BlocProvider(…)`);
///  * generic methods with a parameter mentioning the type parameter, or a
///    `Function` factory (`registerSingleton<Repo>(…)`, `Get.put(c)`,
///    `c.add(Repo.new)` — then the type is what the factory returns).
///
/// Results are keyed by the API's package and by `package/DeclaringClass`
/// (`flutter_modular/Scoped` vs `flutter_modular/ModularContext`).
/// [registrationLibraries] tells, per type, which libraries declared the
/// registration APIs (lookups declared alongside them belong together).
abstract final class ProvidedTypes {
  /// `'<library>#<Type>'` -> libraries of the APIs that registered it, from
  /// the last [scan].
  static final Expando<Map<String, Set<String>>> registrationLibraries = Expando<Map<String, Set<String>>>();

  static Future<Map<String, List<InterfaceType>>> scan(AnalysisSession session, ProjectInfo project, PackageGraph graph) async {
    final Map<String, Map<String, InterfaceType>> found = <String, Map<String, InterfaceType>>{};
    final Map<String, Set<String>> libraries = <String, Set<String>>{};
    final Directory lib = Directory(p.join(project.root, 'lib'));
    if (!lib.existsSync()) return const <String, List<InterfaceType>>{};
    final List<String> files = <String>[
      for (final FileSystemEntity f in lib.listSync(recursive: true))
        if (f is File && f.path.endsWith('.dart')) p.normalize(f.path),
    ]..sort();
    for (final String file in files) {
      final SomeUnitElementResult element = await session.getUnitElement(file);
      if (element is! UnitElementResult) continue;
      final bool relevant = element.fragment.libraryImports.any(
        (LibraryImport i) => graph.isThirdParty(PackageGraph.packageOfUri(i.importedLibrary?.uri.toString())),
      );
      if (!relevant) continue;
      final SomeResolvedUnitResult resolved = await session.getResolvedUnit(file);
      if (resolved is! ResolvedUnitResult) continue;
      resolved.unit.accept(_Collector(graph, found, libraries));
    }
    final Map<String, List<InterfaceType>> result = <String, List<InterfaceType>>{
      for (final MapEntry<String, Map<String, InterfaceType>> e in found.entries) e.key: e.value.values.toList(),
    };
    registrationLibraries[result] = libraries;
    return result;
  }

  static String keyOf(InterfaceType type) => '${type.element.library.uri}#${type.element.name}';
}

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.graph, this.found, this.libraries);

  final PackageGraph graph;
  final Map<String, Map<String, InterfaceType>> found;
  final Map<String, Set<String>> libraries;

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final ConstructorElement? constructor = node.constructorName.element;
    final InterfaceElement? owner = constructor?.enclosingElement;
    final String? package = owner == null ? null : PackageGraph.packageOf(owner);
    final DartType? type = node.staticType;
    if (graph.isThirdParty(package) && owner!.typeParameters.isNotEmpty && type is InterfaceType) {
      final bool providerShaped = constructor!.formalParameters.any((FormalParameterElement p) => p.name == 'create' || p.name == 'value');
      if (providerShaped) _addAll(package!, owner.name, owner.library.uri.toString(), type.typeArguments);
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final Element? method = node.methodName.element;
    final String? package = method == null ? null : PackageGraph.packageOf(method);
    if (method is ExecutableElement && graph.isThirdParty(package) && _registrationShaped(method)) {
      final String? owner = method.enclosingElement?.name;
      final String library = method.library.uri.toString();
      // Type arguments count when written, or deducible from the arguments;
      // otherwise they are just the parameter's bound (`T extends
      // ChangeNotifier` for `addChangeNotifier(Vm.new)`).
      final bool explicit = node.typeArguments != null;
      final bool deducible = method.formalParameters.any((FormalParameterElement p) => _mentions(p.type, method.typeParameters));
      if (explicit || deducible) _addAll(package!, owner, library, node.typeArgumentTypes ?? const <DartType>[]);
      // `c.add(Repo.new)`: the type is what the factory returns.
      _addAll(package!, owner, library, <DartType>[
        for (final Argument a in node.argumentList.arguments)
          if ((a is NamedArgument ? a.argumentExpression : a as Expression).staticType case final FunctionType f) f.returnType,
      ]);
    }
    super.visitMethodInvocation(node);
  }

  /// A generic method receiving its type (or a factory of it), or a plain
  /// `Function` factory: a registration, not a lookup.
  static bool _registrationShaped(ExecutableElement method) {
    final List<TypeParameterElement> parameters = method.typeParameters;
    for (final FormalParameterElement p in method.formalParameters) {
      final DartType t = p.type;
      if (t.isDartCoreFunction) return true;
      if (parameters.isNotEmpty && _mentions(t, parameters)) return true;
    }
    return false;
  }

  static bool _mentions(DartType type, List<TypeParameterElement> parameters) => switch (type) {
    TypeParameterType() => parameters.contains(type.element),
    InterfaceType() => type.typeArguments.any((DartType a) => _mentions(a, parameters)),
    FunctionType() => _mentions(type.returnType, parameters),
    _ => false,
  };

  void _addAll(String package, String? owner, String apiLibrary, Iterable<DartType> types) {
    for (final DartType t in types) {
      if (t is! InterfaceType || t.typeArguments.isNotEmpty) continue; // generic types: not nameable as a placeholder
      if (FlutterTypes.isWidget(t)) continue; // route builders, not state
      final String library = t.element.library.uri.toString();
      if (library.startsWith('dart:')) continue;
      final String key = '$library#${t.element.name}';
      found.putIfAbsent(package, () => <String, InterfaceType>{}).putIfAbsent(key, () => t);
      libraries.putIfAbsent(key, () => <String>{}).add(apiLibrary);
      if (owner != null) found.putIfAbsent('$package/$owner', () => <String, InterfaceType>{}).putIfAbsent(key, () => t);
    }
  }
}
