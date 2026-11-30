import 'package:analyzer/dart/element/element.dart';

import '../edits/name_qualifier.dart';
import '../values/value_codec.dart';

/// Puts a component into a running Flutter environment (§26/§27): the
/// widgets above it that `Theme.of`, `Navigator.of`, `MediaQuery.of`,
/// `Localizations.of`… need. One implementation per environment; new ones
/// (an application context) are new classes registered in
/// [HostEnvironments].
abstract interface class HostEnvironment {
  /// `material`, `cupertino`, `minimal`.
  String get id;

  /// Root widget expression around [component] (already rendered Dart).
  /// [screen]: the component is a full page (no extra page scaffold).
  String root(String component, {required bool screen, required NameQualifier names});
}

class MaterialEnvironment implements HostEnvironment {
  const MaterialEnvironment();

  @override
  String get id => 'material';

  @override
  String root(String component, {required bool screen, required NameQualifier names}) {
    String m(String name) => names.qualify(name, importId: LibraryFamilyResolver.material);
    String w(String name) => names.qualify(name, importId: LibraryFamilyResolver.widgets);
    final String home = screen ? component : '${m('Scaffold')}(body: ${w('Center')}(child: $component))';
    return '${m('MaterialApp')}(debugShowCheckedModeBanner: false, home: $home)';
  }
}

class CupertinoEnvironment implements HostEnvironment {
  const CupertinoEnvironment();

  @override
  String get id => 'cupertino';

  @override
  String root(String component, {required bool screen, required NameQualifier names}) {
    String c(String name) => names.qualify(name, importId: LibraryFamilyResolver.cupertino);
    String w(String name) => names.qualify(name, importId: LibraryFamilyResolver.widgets);
    final String home = screen ? component : '${c('CupertinoPageScaffold')}(child: ${w('Center')}(child: $component))';
    return '${c('CupertinoApp')}(debugShowCheckedModeBanner: false, home: $home)';
  }
}

/// Only the widgets layer (`WidgetsApp`): directionality, media query,
/// localizations, a default text style — no design system.
class MinimalEnvironment implements HostEnvironment {
  const MinimalEnvironment();

  @override
  String get id => 'minimal';

  @override
  String root(String component, {required bool screen, required NameQualifier names}) {
    String w(String name) => names.qualify(name, importId: LibraryFamilyResolver.widgets);
    final String body = screen ? component : '${w('Center')}(child: $component)';
    return '${w('WidgetsApp')}(debugShowCheckedModeBanner: false, color: const ${w('Color')}(0xFF2196F3), '
        'textStyle: const ${w('TextStyle')}(color: ${w('Color')}(0xFF000000), fontSize: 14), '
        'builder: (context, child) => ${w('ColoredBox')}(color: const ${w('Color')}(0xFFFFFFFF), child: $body))';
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
