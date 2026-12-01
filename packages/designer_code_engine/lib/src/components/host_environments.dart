import 'package:analyzer/dart/element/element.dart';

import '../edits/name_qualifier.dart';
import '../values/value_codec.dart';

/// Puts a component into a running Flutter environment (§26/§27): the
/// widgets above it that `Theme.of`, `Navigator.of`, `MediaQuery.of`,
/// `Localizations.of`… need. One implementation per design system; new ones
/// are new classes registered in [HostEnvironments].
abstract interface class HostEnvironment {
  /// `material`, `cupertino`, `minimal`.
  String get id;

  /// The page around [component] (already rendered Dart): a scaffold and
  /// centering, or the component itself when it is a full [screen].
  String page(String component, {required bool screen, required NameQualifier names});

  /// The whole host root: an app widget around [page].
  String root(String component, {required bool screen, required NameQualifier names});
}

class MaterialEnvironment implements HostEnvironment {
  const MaterialEnvironment();

  @override
  String get id => 'material';

  @override
  String page(String component, {required bool screen, required NameQualifier names}) => screen
      ? component
      : '${names.qualify('Scaffold', importId: LibraryFamilyResolver.material)}'
            '(body: ${names.qualify('Center', importId: LibraryFamilyResolver.widgets)}(child: $component))';

  @override
  String root(String component, {required bool screen, required NameQualifier names}) =>
      '${names.qualify('MaterialApp', importId: LibraryFamilyResolver.material)}'
      '(debugShowCheckedModeBanner: false, home: ${page(component, screen: screen, names: names)})';
}

class CupertinoEnvironment implements HostEnvironment {
  const CupertinoEnvironment();

  @override
  String get id => 'cupertino';

  @override
  String page(String component, {required bool screen, required NameQualifier names}) => screen
      ? component
      : '${names.qualify('CupertinoPageScaffold', importId: LibraryFamilyResolver.cupertino)}'
            '(child: ${names.qualify('Center', importId: LibraryFamilyResolver.widgets)}(child: $component))';

  @override
  String root(String component, {required bool screen, required NameQualifier names}) =>
      '${names.qualify('CupertinoApp', importId: LibraryFamilyResolver.cupertino)}'
      '(debugShowCheckedModeBanner: false, home: ${page(component, screen: screen, names: names)})';
}

/// Only the widgets layer (`WidgetsApp`): directionality, media query,
/// localizations, a default text style — no design system.
class MinimalEnvironment implements HostEnvironment {
  const MinimalEnvironment();

  @override
  String get id => 'minimal';

  @override
  String page(String component, {required bool screen, required NameQualifier names}) {
    String w(String name) => names.qualify(name, importId: LibraryFamilyResolver.widgets);
    return '${w('ColoredBox')}(color: const ${w('Color')}(0xFFFFFFFF), child: ${screen ? component : '${w('Center')}(child: $component)'})';
  }

  @override
  String root(String component, {required bool screen, required NameQualifier names}) {
    String w(String name) => names.qualify(name, importId: LibraryFamilyResolver.widgets);
    return '${w('WidgetsApp')}(debugShowCheckedModeBanner: false, color: const ${w('Color')}(0xFF2196F3), '
        'textStyle: const ${w('TextStyle')}(color: ${w('Color')}(0xFF000000), fontSize: 14), '
        'builder: (context, child) => ${page(component, screen: screen, names: names)})';
  }
}

class HostEnvironments {
  HostEnvironments([List<HostEnvironment>? environments])
    : _byId = <String, HostEnvironment>{
        for (final HostEnvironment e in environments ?? const <HostEnvironment>[MaterialEnvironment(), CupertinoEnvironment(), MinimalEnvironment()])
          e.id: e,
      };

  final Map<String, HostEnvironment> _byId;

  Iterable<String> get ids => _byId.keys;

  HostEnvironment? byId(String id) => _byId[id];

  /// `auto` (§27): Cupertino when the component's libraries use Cupertino
  /// and never Material; Material otherwise (it also hosts widgets-only
  /// components, and most apps are Material).
  HostEnvironment detect(LibraryElement library) {
    final Set<String> families = _families(library);
    if (families.contains(LibraryFamilyResolver.cupertino) && !families.contains(LibraryFamilyResolver.material)) {
      return _byId['cupertino'] ?? _byId.values.first;
    }
    return _byId['material'] ?? _byId.values.first;
  }

  /// Flutter design-system families imported by [library] and the project
  /// libraries it imports (same package), transitively.
  static Set<String> _families(LibraryElement library) {
    final String? package = RegExp(r'^package:([^/]+)/').firstMatch(library.uri.toString())?.group(1);
    final Set<String> families = <String>{};
    final Set<LibraryElement> seen = <LibraryElement>{};
    final List<LibraryElement> queue = <LibraryElement>[library];
    while (queue.isNotEmpty && seen.length < 200) {
      final LibraryElement current = queue.removeLast();
      if (!seen.add(current)) continue;
      for (final LibraryFragment fragment in current.fragments) {
        for (final LibraryImport import in fragment.libraryImports) {
          final LibraryElement? imported = import.importedLibrary;
          if (imported == null) continue;
          final String uri = imported.uri.toString();
          families.add(LibraryFamilyResolver.familyOf(uri));
          if (package != null && uri.startsWith('package:$package/')) queue.add(imported);
        }
      }
    }
    return families;
  }
}
