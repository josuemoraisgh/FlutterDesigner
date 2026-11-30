import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../analysis/flutter_types.dart';
import '../edits/name_qualifier.dart';
import '../registry/template_builder.dart';
import '../registry/widget_definition.dart';
import '../values/codecs.dart' show dartString;

/// What a provider gets to produce a value for one parameter.
class PreviewValueRequest {
  const PreviewValueRequest({required this.name, required this.depth, required this.values});

  /// Parameter name (texts are derived from it: `nome` → 'Nome').
  final String name;
  final int depth;

  /// For recursion (a model built from its constructor needs values too).
  final PreviewValues values;
}

/// Produces a design-time value (a template with `@{Name|import}`
/// placeholders) for a type, or null when it cannot — then the next
/// provider tries. New kinds of values are new providers (open/closed).
abstract interface class PreviewValueProvider {
  String? valueFor(DartType type, PreviewValueRequest request);
}

/// Design-time values for the required parameters of a component, so it can
/// be instantiated in isolation (§19–§22). Never arbitrary: a parameter no
/// provider can satisfy is reported as missing (the user then supplies
/// design-time data in `flutter_designer.yaml`).
class PreviewValues {
  PreviewValues(this.providers, {this.maxDepth = 3});

  /// The standard chain. [factories]: per type name, user-declared
  /// expressions (`flutter_designer.yaml` › `factories`), tried first.
  /// [project]: design-time factories the project declares in Dart.
  factory PreviewValues.standard({
    Map<String, String> factories = const <String, String>{},
    ProjectFactories project = ProjectFactories.none,
  }) => PreviewValues(<PreviewValueProvider>[
    DeclaredFactories(factories),
    project,
    const CoreValues(),
    const CallbackValues(),
    const WidgetValues(),
    const StaticInstances(),
    const ConstructedValues(),
  ]);

  final List<PreviewValueProvider> providers;
  final int maxDepth;

  String? valueFor(DartType type, String name, {int depth = 0}) {
    if (depth > maxDepth) return null;
    final PreviewValueRequest request = PreviewValueRequest(name: name, depth: depth, values: this);
    for (final PreviewValueProvider provider in providers) {
      final String? value = provider.valueFor(type, request);
      if (value != null) return value;
    }
    // A nullable parameter can always be null.
    return FlutterTypes.isNullable(type) ? 'null' : null;
  }

  /// `@{Class|import}(a: …, b: …)` with every required parameter provided
  /// ([overrides] first: design-time data per parameter), plus the names of
  /// those that could not be.
  Instantiation instantiate(
    InterfaceElement element,
    ConstructorElement constructor, {
    required String importId,
    Map<String, String> overrides = const <String, String>{},
    int depth = 0,
  }) {
    final List<String> positional = <String>[];
    final List<String> named = <String>[];
    final List<String> missing = <String>[];
    final Map<String, String> values = <String, String>{};
    final Set<String> declared = <String>{};
    for (final FormalParameterElement p in constructor.formalParameters) {
      final String name = p.name ?? 'arg';
      final String? override = overrides[name];
      if (!p.isRequired && override == null) continue;
      final String? value = override != null
          ? WidgetDefinition.qualifyTypeNames(override, importId)
          : valueFor(p.type, name, depth: depth + 1);
      if (value == null) {
        missing.add('$name: ${p.type.getDisplayString()}');
        continue;
      }
      values[name] = value;
      if (override != null) declared.add(name);
      if (p.isNamed) {
        named.add('$name: $value');
      } else {
        positional.add(value);
      }
    }
    final String ctor = constructor.name == null || constructor.name == 'new' ? '' : '.${constructor.name}';
    return Instantiation(
      call: '@{${element.name}|$importId}$ctor(${<String>[...positional, ...named].join(', ')})',
      missing: missing,
      values: values,
      declared: declared,
    );
  }

  static String importOf(Element element) => LibraryFamilyResolver.publicLibraryFor(element.library!.uri.toString());
}

/// A constructor call with design-time arguments.
class Instantiation {
  const Instantiation({required this.call, required this.missing, required this.values, required this.declared});

  /// Template (`@{Name|import}` placeholders).
  final String call;

  /// `name: Type` of required parameters nothing could provide.
  final List<String> missing;

  /// Parameter → value used (templates).
  final Map<String, String> values;

  /// Parameters whose value came from design-time data, not generated.
  final Set<String> declared;

  Map<String, Object?> toJson() => <String, Object?>{
    'arguments': <String, Object?>{
      for (final MapEntry<String, String> e in values.entries)
        e.key: <String, Object?>{'value': TemplateRenderer.display(e.value), 'source': declared.contains(e.key) ? 'designTimeData' : 'generated'},
    },
    'missing': missing,
  };
}

/// Design-time factories written in Dart by the project (§22): public
/// top-level functions or getters without required parameters that return
/// exactly the type, named for the purpose (`previewCliente()`,
/// `sampleOrder`, `fakeUser()`, `demoProduct`, `mockSettings()`).
class ProjectFactories implements PreviewValueProvider {
  const ProjectFactories(this._byType);

  static const ProjectFactories none = ProjectFactories(<InterfaceElement, String>{});
  static final RegExp _purpose = RegExp(r'^(preview|sample|example|demo|fake|mock|designTime)', caseSensitive: false);

  final Map<InterfaceElement, String> _byType;

  static ProjectFactories index(Iterable<LibraryElement> libraries) {
    final Map<InterfaceElement, String> byType = <InterfaceElement, String>{};
    for (final LibraryElement library in libraries) {
      final String uri = library.uri.toString();
      for (final TopLevelFunctionElement f in library.topLevelFunctions) {
        final DartType t = f.returnType;
        if (f.name == null || !_purpose.hasMatch(f.name!) || t is! InterfaceType || t.typeArguments.isNotEmpty) continue;
        if (f.formalParameters.any((FormalParameterElement p) => p.isRequired)) continue;
        byType.putIfAbsent(t.element, () => '@{${f.name}|$uri}()');
      }
      for (final GetterElement g in library.getters) {
        final DartType t = g.returnType;
        if (g.name == null || !_purpose.hasMatch(g.name!) || t is! InterfaceType || t.typeArguments.isNotEmpty) continue;
        byType.putIfAbsent(t.element, () => '@{${g.name}|$uri}');
      }
    }
    return ProjectFactories(byType);
  }

  @override
  String? valueFor(DartType type, PreviewValueRequest request) => type is InterfaceType ? _byType[type.element] : null;
}

/// `factories:` of `flutter_designer.yaml`: `Cliente: "Cliente(id: 1, nome: 'Ana')"`.
class DeclaredFactories implements PreviewValueProvider {
  const DeclaredFactories(this.factories);

  final Map<String, String> factories;

  @override
  String? valueFor(DartType type, PreviewValueRequest request) {
    if (type is! InterfaceType) return null;
    final String? expression = factories[type.element.name];
    return expression == null ? null : WidgetDefinition.qualifyTypeNames(expression, PreviewValues.importOf(type.element));
  }
}

/// Text from the parameter name, small numbers, `false`, dates, durations,
/// colors, icons, the first enum value, empty collections.
class CoreValues implements PreviewValueProvider {
  const CoreValues();

  @override
  String? valueFor(DartType type, PreviewValueRequest request) {
    final DartType t = type;
    if (t.isDartCoreString) return dartString(TemplateBuilder.humanize(request.name));
    if (t.isDartCoreInt || t.isDartCoreNum) return '1';
    if (t.isDartCoreDouble) return '1.0';
    if (t.isDartCoreBool) return 'false';
    if (t is! InterfaceType) return null;
    final InterfaceElement element = t.element;
    final String library = element.library.uri.toString();
    if (library == 'dart:core') {
      switch (element.name) {
        case 'DateTime':
          return 'DateTime(2026, 1, 1)';
        case 'Duration':
          return 'const Duration(seconds: 1)';
        case 'Uri':
          return "Uri.parse('https://example.com')";
        case 'List' || 'Iterable' || 'Set' || 'Map':
          return 'const ${element.name == 'Map' || element.name == 'Set' ? '{}' : '[]'}';
      }
    }
    if (FlutterTypes.isExactly(t, FlutterTypes.color)) return 'const @{Color|flutter:widgets}(0xFF2196F3)';
    if (FlutterTypes.isExactly(t, FlutterTypes.iconData)) return '@{Icons|flutter:material}.star';
    if (element is EnumElement && element.constants.isNotEmpty) {
      return '@{${element.name}|${PreviewValues.importOf(element)}}.${element.constants.first.name}';
    }
    return null;
  }
}

/// Callbacks do nothing; functions returning a value return a design value.
class CallbackValues implements PreviewValueProvider {
  const CallbackValues();

  @override
  String? valueFor(DartType type, PreviewValueRequest request) {
    if (type is! FunctionType) return null;
    final List<FormalParameterElement> positional = <FormalParameterElement>[for (final p in type.formalParameters) if (p.isPositional) p];
    final String parameters = List<String>.generate(positional.length, (int i) => '_' * (i + 1)).join(', ');
    final DartType returns = type.returnType;
    if (returns is VoidType || returns.isDartCoreNull) return '($parameters) {}';
    if (returns.isDartAsyncFuture && returns is InterfaceType && (returns.typeArguments.isEmpty || returns.typeArguments.single is VoidType)) {
      return '($parameters) async {}';
    }
    final String? value = request.values.valueFor(returns, request.name, depth: request.depth + 1);
    return value == null ? null : '($parameters) => $value';
  }
}

/// A `Placeholder` wherever it fits (a child slot typed `Widget`).
class WidgetValues implements PreviewValueProvider {
  const WidgetValues();

  static const ClassRef _stateless = ClassRef('package:flutter/src/widgets/framework.dart', 'StatelessWidget');

  @override
  String? valueFor(DartType type, PreviewValueRequest request) {
    if (FlutterTypes.isExactly(type, FlutterTypes.widget) || FlutterTypes.isExactly(type, _stateless)) {
      return 'const @{Placeholder|flutter:widgets}()';
    }
    return null;
  }
}

/// A ready-made instance the class itself offers: a static field/getter
/// (`static const Cliente vazio`), or a static method / named constructor
/// without required parameters (`Cliente.sample()`) — purpose-named ones
/// (`preview`, `sample`, `example`, `demo`, `fake`, `mock`, `empty`) first.
class StaticInstances implements PreviewValueProvider {
  const StaticInstances();

  static final RegExp _purpose = RegExp(r'^(preview|sample|example|demo|fake|mock|empty|placeholder)', caseSensitive: false);

  @override
  String? valueFor(DartType type, PreviewValueRequest request) {
    if (type is! InterfaceType) return null;
    final InterfaceElement element = type.element;
    if (element.library.uri.toString().startsWith('dart:')) return null;
    final String owner = '@{${element.name}|${PreviewValues.importOf(element)}}';
    bool returnsSelf(DartType t) => t is InterfaceType && t.element == element;
    bool noRequired(ExecutableElement e) => !e.formalParameters.any((FormalParameterElement p) => p.isRequired);
    final List<(String, bool)> found = <(String, bool)>[
      for (final GetterElement g in element.getters)
        if (g.isStatic && g.isPublic && g.name != null && returnsSelf(g.returnType)) ('$owner.${g.name}', _purpose.hasMatch(g.name!)),
      for (final MethodElement m in element.methods)
        if (m.isStatic && m.isPublic && m.name != null && returnsSelf(m.returnType) && noRequired(m)) ('$owner.${m.name}()', _purpose.hasMatch(m.name!)),
      for (final ConstructorElement c in element.constructors)
        if (c.isPublic && c.name != null && c.name != 'new' && _purpose.hasMatch(c.name!) && noRequired(c)) ('$owner.${c.name}()', true),
    ];
    if (found.isEmpty) return null;
    return (found.where(((String, bool) f) => f.$2).firstOrNull ?? found.first).$1;
  }
}

/// Builds a model from its public constructor when every required
/// parameter can itself be provided (depth-limited); an abstract type with
/// exactly one concrete project subtype uses that subtype.
class ConstructedValues implements PreviewValueProvider {
  const ConstructedValues();

  @override
  String? valueFor(DartType type, PreviewValueRequest request) {
    if (type is! InterfaceType) return null;
    final InterfaceElement element = type.element;
    if (element.library.uri.toString().startsWith('dart:') || FlutterTypes.isWidgetElement(element)) return null;
    if (element is! ClassElement || element.isAbstract || element.isSealed || type.typeArguments.isNotEmpty) return null;
    final ConstructorElement? constructor = element.unnamedConstructor ?? element.constructors.where((ConstructorElement c) => c.isPublic).firstOrNull;
    if (constructor == null || !constructor.isPublic) return null;
    final Instantiation built = request.values.instantiate(
      element,
      constructor,
      importId: PreviewValues.importOf(element),
      depth: request.depth,
    );
    return built.missing.isEmpty ? built.call : null;
  }
}
