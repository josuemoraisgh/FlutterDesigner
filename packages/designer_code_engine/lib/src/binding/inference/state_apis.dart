import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:path/path.dart' as p;

import '../../analysis/flutter_types.dart';
import '../../project/project_info.dart';
import 'package_graph.dart';

/// Names that, by ecosystem convention, subscribe the caller to changes.
bool isReactiveName(String name) {
  final String n = name.toLowerCase();
  return n.contains('watch') || n.startsWith('listen') || n.startsWith('observe') || n.startsWith('subscribe');
}

/// "Give me a `T`": `{context}.watch<T>()`, `inject<T>()`, `GetIt.I.get<T>()`,
/// `Get.find<T>()` — any generic API of a dependency with that shape.
class TypeLookup {
  const TypeLookup({required this.template, required this.package, required this.library, required this.name, required this.needsContext});

  /// Template with `{T}` (and `{context}` when [needsContext]).
  final String template;

  /// Package declaring the API (`provider` for `context.watch`, even when
  /// re-exported by flutter_bloc).
  final String package;

  /// Library declaring the lookup (registrations declared in the same
  /// library pair with it first).
  final String library;
  final String name;
  final bool needsContext;

  bool get reactive => isReactiveName(name);
}

/// "Give me the value of this key": methods of a handle such as Riverpod's
/// `WidgetRef` — `T watch<T>(ProviderListenable<T> key)`, or `void
/// invalidate(ProviderOrFamily key)` (an action on the key).
class KeyLookup {
  const KeyLookup({
    required this.handle,
    required this.method,
    required this.key,
    required this.valueIndex,
    required this.package,
  });

  final InterfaceElement handle;
  final String method;

  /// Class of the key parameter (`ProviderListenable`).
  final InterfaceElement key;

  /// Which type argument of the key is the value (`T` of
  /// `ProviderListenable<T>`), or -1 for actions (`void m(Key key)`).
  final int valueIndex;
  final String package;

  bool get returnsValue => valueIndex >= 0;
  bool get reactive => isReactiveName(method);
}

/// A dependency's widget that rebuilds its builder when the reactive values
/// read inside change (MobX `Observer`, GetX `Obx`, `SignalBuilder`): a
/// widget whose only required parameter is a `Widget Function([BuildContext])`.
class TrackingWrapper {
  const TrackingWrapper({required this.template, required this.widget, required this.package});

  /// Template around `$child`.
  final String template;
  final String widget;
  final String package;
}

/// State APIs of the project's dependencies, found by shape only.
class StateApis {
  const StateApis._(this.contextLookups, this.globalLookups, this.keyLookups, this.wrappers);

  static const StateApis empty = StateApis._(<TypeLookup>[], <TypeLookup>[], <KeyLookup>[], <TrackingWrapper>[]);

  static Future<StateApis> load(AnalysisSession session, ProjectInfo project, PackageGraph graph) async {
    final Map<String, TypeLookup> context = <String, TypeLookup>{};
    final Map<String, TypeLookup> global = <String, TypeLookup>{};
    final Map<String, KeyLookup> keys = <String, KeyLookup>{};
    final Map<String, TrackingWrapper> wrappers = <String, TrackingWrapper>{};
    for (final String dependency in project.thirdPartyDependencies) {
      final PackageLocation? location = project.packages[dependency];
      if (location == null) continue;
      final Directory lib = Directory(location.libRoot);
      if (!lib.existsSync()) continue;
      for (final FileSystemEntity file in lib.listSync()) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        final String uri = 'package:$dependency/${p.basename(file.path)}';
        final SomeLibraryElementResult result = await session.getLibraryByUri(uri);
        if (result is! LibraryElementResult) continue;
        final Map<String, Element> names = result.element.exportNamespace.definedNames2;
        final List<ExtensionElement> extensions = <ExtensionElement>[for (final Element e in names.values) if (e is ExtensionElement) e];
        for (final Element element in names.values) {
          final String? package = PackageGraph.packageOf(element);
          if (!graph.isThirdParty(package) || _deprecated(element)) continue;
          switch (element) {
            case ExtensionElement() when element.name != null && FlutterTypes.isExactly(element.extendedType, FlutterTypes.buildContext):
              for (final MethodElement m in element.methods) {
                if (_lookupShape(m)) {
                  final TypeLookup lookup = TypeLookup(
                    template: '@use{${element.name}|$uri}{context}.${m.name}<{T}>()',
                    package: package!,
                    library: element.library.uri.toString(),
                    name: m.name!,
                    needsContext: true,
                  );
                  // Import from the declaring package when the project depends on
                  // it directly, else through the package re-exporting it.
                  final String key = '$package.${m.name}';
                  final TypeLookup? existing = context[key];
                  if (existing == null || (dependency == package && !existing.template.contains('|package:$package/'))) {
                    context[key] = lookup;
                  }
                }
              }
            case TopLevelFunctionElement() when _lookupShape(element):
              global.putIfAbsent('$package.${element.name}', () {
                return TypeLookup(
                  template: '@{${element.name}|$uri}<{T}>()',
                  package: package!,
                  library: element.library.uri.toString(),
                  name: element.name!,
                  needsContext: false,
                );
              });
            // Top-level variables appear in a namespace as their getter.
            case GetterElement(variable: TopLevelVariableElement()) when element.name != null && !element.name!.startsWith('_'):
              for (final (String name, ExecutableElement method) in _lookupMethods(element.returnType, extensions)) {
                global.putIfAbsent('$package.${element.name}.$name', () {
                  return TypeLookup(
                    template: '@{${element.name}|$uri}.$name<{T}>()',
                    package: package!,
                    library: method.library.uri.toString(),
                    name: name,
                    needsContext: false,
                  );
                });
              }
            case InterfaceElement() when element.name != null && !element.name!.startsWith('_'):
              _classApis(element, uri, package!, graph, extensions, global, keys, wrappers);
            default:
              break;
          }
        }
      }
    }
    return StateApis._(context.values.toList(), global.values.toList(), keys.values.toList(), wrappers.values.toList());
  }

  final List<TypeLookup> contextLookups;
  final List<TypeLookup> globalLookups;
  final List<KeyLookup> keyLookups;
  final List<TrackingWrapper> wrappers;

  static void _classApis(
    InterfaceElement cls,
    String uri,
    String package,
    PackageGraph graph,
    List<ExtensionElement> extensions,
    Map<String, TypeLookup> global,
    Map<String, KeyLookup> keys,
    Map<String, TrackingWrapper> wrappers,
  ) {
    final String name = cls.name!;
    // Static lookups: `Modular.get<T>()`.
    for (final MethodElement m in cls.methods) {
      if (m.isStatic && _lookupShape(m)) {
        global.putIfAbsent('$package.$name.${m.name}', () {
          return TypeLookup(
            template: '@{$name|$uri}.${m.name}<{T}>()',
            package: package,
            library: cls.library.uri.toString(),
            name: m.name!,
            needsContext: false,
          );
        });
      }
    }
    // Singletons: `GetIt.I.get<T>()` (shortest accessor name wins).
    final List<GetterElement> singletons = <GetterElement>[
      for (final GetterElement g in cls.getters)
        if (g.isStatic && g.name != null && !g.name!.startsWith('_') && g.returnType is InterfaceType && (g.returnType as InterfaceType).element == cls) g,
    ]..sort((GetterElement a, GetterElement b) => a.name!.length.compareTo(b.name!.length));
    if (singletons.isNotEmpty) {
      final String accessor = singletons.first.name!;
      for (final (String method, ExecutableElement element) in _lookupMethods(cls.thisType, extensions)) {
        global.putIfAbsent('$package.$name.$accessor.$method', () {
          return TypeLookup(
            template: '@{$name|$uri}.$accessor.$method<{T}>()',
            package: package,
            library: element.library.uri.toString(),
            name: method,
            needsContext: false,
          );
        });
      }
    }
    // Handles with key lookups: `ref.watch(provider)`, `ref.invalidate(provider)`.
    for (final MethodElement m in cls.methods) {
      final KeyLookup? key = _keyLookup(cls, m, package, graph);
      if (key != null) keys.putIfAbsent('$package.$name.${m.name}', () => key);
    }
    // Tracking wrappers.
    final TrackingWrapper? wrapper = _wrapper(cls, uri, package);
    if (wrapper != null) wrappers.putIfAbsent('$package.$name', () => wrapper);
  }

  /// `T m<T>()`: public, not deprecated, optional parameters allowed — but
  /// none of type `T` (that is a chooser such as `responsiveValue<T>(mobile:
  /// …)`, not a lookup).
  static bool _lookupShape(ExecutableElement m) {
    final String? name = m.name;
    if (name == null || name.startsWith('_') || m.typeParameters.length != 1 || _deprecated(m)) return false;
    final TypeParameterElement t = m.typeParameters.single;
    final DartType returns = m.returnType;
    if (returns is! TypeParameterType || returns.element != t) return false;
    return !m.formalParameters.any((FormalParameterElement p) => p.isRequired || _mentions(p.type, t));
  }

  static bool _mentions(DartType type, TypeParameterElement t) => switch (type) {
    TypeParameterType() => type.element == t,
    InterfaceType() => type.typeArguments.any((DartType a) => _mentions(a, t)),
    FunctionType() => _mentions(type.returnType, t) || type.formalParameters.any((FormalParameterElement p) => _mentions(p.type, t)),
    _ => false,
  };

  /// Lookup-shaped methods of [type], including applicable extensions;
  /// `call` only when nothing else is available.
  static List<(String, ExecutableElement)> _lookupMethods(DartType type, List<ExtensionElement> extensions) {
    if (type is! InterfaceType) return const <(String, ExecutableElement)>[];
    final List<(String, ExecutableElement)> found = <(String, ExecutableElement)>[
      for (final InterfaceType t in <InterfaceType>[type, ...type.allSupertypes])
        for (final MethodElement m in t.element.methods)
          if (!m.isStatic && _lookupShape(m)) (m.name!, m),
      for (final ExtensionElement e in extensions)
        if (e.extendedType is InterfaceType && FlutterTypes.isSubtypeOf(type, _ref((e.extendedType as InterfaceType).element)))
          for (final MethodElement m in e.methods)
            if (!m.isStatic && _lookupShape(m)) (m.name!, m),
    ];
    final List<(String, ExecutableElement)> named = <(String, ExecutableElement)>[
      for (final (String, ExecutableElement) f in found)
        if (f.$1 != 'call') f,
    ];
    final Set<String> seen = <String>{};
    return <(String, ExecutableElement)>[
      for (final (String, ExecutableElement) f in named.isEmpty ? found : named)
        if (seen.add(f.$1)) f,
    ];
  }

  static ClassRef _ref(InterfaceElement e) => ClassRef(e.library.uri.toString(), e.name!);

  static KeyLookup? _keyLookup(InterfaceElement handle, MethodElement m, String package, PackageGraph graph) {
    final String? name = m.name;
    if (name == null || m.isStatic || name.startsWith('_') || _deprecated(m)) return null;
    final List<FormalParameterElement> required = <FormalParameterElement>[for (final p in m.formalParameters) if (p.isRequired) p];
    if (required.length != 1 || !required.single.isPositional) return null;
    final DartType keyType = required.single.type;
    if (keyType is! InterfaceType || FlutterTypes.isExactly(keyType, FlutterTypes.buildContext)) return null;
    // A key is a type of the package's own (ProviderListenable), never Object
    // or an SDK type — otherwise every value would look like a key.
    if (!graph.isThirdParty(PackageGraph.packageOf(keyType.element))) return null;
    if (!m.isPublic) return null;
    if (m.typeParameters.length == 1) {
      final DartType returns = m.returnType;
      final TypeParameterElement t = m.typeParameters.single;
      if (returns is! TypeParameterType || returns.element != t) return null;
      final int index = keyType.typeArguments.indexWhere((DartType a) => a is TypeParameterType && a.element == t);
      if (index < 0) return null;
      return KeyLookup(handle: handle, method: name, key: keyType.element, valueIndex: index, package: package);
    }
    if (m.typeParameters.isEmpty && m.returnType is VoidType && keyType.typeArguments.isEmpty) {
      return KeyLookup(handle: handle, method: name, key: keyType.element, valueIndex: -1, package: package);
    }
    return null;
  }

  static TrackingWrapper? _wrapper(InterfaceElement cls, String uri, String package) {
    if (cls is! ClassElement || cls.isAbstract || cls.typeParameters.isNotEmpty || !FlutterTypes.isWidgetElement(cls)) return null;
    for (final ConstructorElement constructor in cls.constructors) {
      if (!constructor.isPublic || _deprecated(constructor)) continue;
      final List<FormalParameterElement> required = <FormalParameterElement>[
        for (final p in constructor.formalParameters) if (p.isRequired) p,
      ];
      if (required.length != 1) continue;
      final FormalParameterElement builder = required.single;
      final DartType type = builder.type;
      if (type is! FunctionType || !FlutterTypes.isWidget(type.returnType)) continue;
      final List<FormalParameterElement> params = type.formalParameters;
      final String closure;
      if (params.isEmpty) {
        closure = r'() => $child';
      } else if (params.length == 1 && FlutterTypes.isExactly(params.single.type, FlutterTypes.buildContext)) {
        closure = r'(context) => $child';
      } else {
        continue;
      }
      final String ctor = constructor.name == null || constructor.name == 'new' ? '' : '.${constructor.name}';
      final String argument = builder.isNamed ? '${builder.name}: $closure' : closure;
      return TrackingWrapper(template: '@{${cls.name}|$uri}$ctor($argument)', widget: cls.name!, package: package);
    }
    return null;
  }

  static bool _deprecated(Element e) => e.metadata.hasDeprecated;
}
