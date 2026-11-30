import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/nullability_suffix.dart';
import 'package:analyzer/dart/element/type.dart';

import 'package:path/path.dart' as p;

import '../analysis/flutter_types.dart';
import '../edits/name_qualifier.dart';
import '../project/project_info.dart';
import '../registry/template_builder.dart';
import 'binding_model.dart';
import 'project_symbols.dart';
import 'state_actions.dart';

/// Finds what a widget can read from its `BuildContext`, in any library
/// the project can use, without knowing any package:
///  * static accessors taking just the context: `Theme.of`, `MediaQuery.sizeOf`,
///    `AppLocalizations.of`, `GoRouterState.of`… (not `maybeOf`, not generic);
///  * getters of extensions on `BuildContext` (`context.l10n`, GetX's
///    `context.width`…).
abstract final class ContextAccessorIndex {
  static Future<List<ContextAccessor>> load(
    AnalysisSession session,
    ProjectInfo project,
    LibraryElement library,
    ProjectSymbols symbols,
  ) async {
    final Map<LibraryElement, bool> libraries = <LibraryElement, bool>{library: true};
    for (final LibraryImport import in library.firstFragment.libraryImports) {
      final LibraryElement? imported = import.importedLibrary;
      if (imported != null) libraries[imported] = true;
    }
    for (final LibraryElement own in symbols.libraries) {
      libraries.putIfAbsent(own, () => true);
    }
    // Every public library of each direct dependency (not only
    // `package:x/x.dart`: signals ships `signals_flutter.dart` beside it).
    for (final String dependency in project.thirdPartyDependencies) {
      final PackageLocation? location = project.packages[dependency];
      final Directory? lib = location == null ? null : Directory(location.libRoot);
      if (lib == null || !lib.existsSync()) continue;
      for (final FileSystemEntity file in lib.listSync()) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        final SomeLibraryElementResult result = await session.getLibraryByUri('package:$dependency/${p.basename(file.path)}');
        if (result is LibraryElementResult) libraries.putIfAbsent(result.element, () => false);
      }
    }
    final String projectPrefix = 'package:${project.name}/';
    final Map<String, ContextAccessor> found = <String, ContextAccessor>{};
    for (final MapEntry<LibraryElement, bool> entry in libraries.entries) {
      if (entry.key.uri.toString().startsWith('dart:')) continue;
      for (final Element element in entry.key.exportNamespace.definedNames2.values) {
        switch (element) {
          case InterfaceElement():
            for (final MethodElement method in element.methods) {
              final ContextAccessor? accessor = _static(element, method, entry.value, projectPrefix);
              if (accessor != null) found.putIfAbsent(accessor.template, () => accessor);
            }
          case ExtensionElement():
            for (final ContextAccessor accessor in _extension(element, entry.value, projectPrefix)) {
              found.putIfAbsent(accessor.template, () => accessor);
            }
          default:
            break;
        }
      }
    }
    return found.values.toList();
  }

  static ContextAccessor? _static(InterfaceElement owner, MethodElement method, bool inScope, String projectPrefix) {
    final String? name = method.name;
    if (name == null || !method.isStatic || name.startsWith('_') || name.startsWith('maybe')) return null;
    if (name != 'of' && !name.endsWith('Of')) return null;
    if (method.typeParameters.isNotEmpty || method.metadata.hasDeprecated || owner.metadata.hasDeprecated) return null;
    final List<FormalParameterElement> parameters = method.formalParameters;
    if (parameters.isEmpty || !parameters.first.isRequiredPositional || !FlutterTypes.isExactly(parameters.first.type, FlutterTypes.buildContext)) {
      return null;
    }
    if (parameters.skip(1).any((FormalParameterElement p) => p.isRequired)) return null;
    final DartType returns = method.returnType;
    if (returns is! InterfaceType) return null;
    final bool nullable = FlutterTypes.isNullable(returns);
    final String className = owner.name!;
    final bool sdk = _isSdk(owner);
    final bool own = _isProject(owner, projectPrefix);
    return ContextAccessor(
      sdk: sdk,
      project: own,
      // Outside the project, only data (ThemeData, MediaQueryData, Size,
      // GoRouterState, primitives…) is bindable; machinery (NavigatorState,
      // ProviderContainer…) is for actions.
      data: own || _isData(returns),
      // `of` returning a nullable value asserts presence by convention (AppLocalizations.of(context)!).
      template: '@{$className|${_import(owner)}}.$name({context})${nullable ? '!' : ''}',
      type: nullable ? _nonNullable(returns) : returns,
      group: className,
      inScope: inScope,
    );
  }

  static Iterable<ContextAccessor> _extension(ExtensionElement extension, bool inScope, String projectPrefix) sync* {
    final bool own = _isProject(extension, projectPrefix);
    final String? name = extension.name;
    if (name == null || name.startsWith('_') || !FlutterTypes.isExactly(extension.extendedType, FlutterTypes.buildContext)) return;
    for (final GetterElement getter in extension.getters) {
      final String? member = getter.name;
      if (member == null || getter.isStatic || member.startsWith('_') || getter.metadata.hasDeprecated) continue;
      final DartType type = getter.returnType;
      if (type is! InterfaceType) continue;
      yield ContextAccessor(
        sdk: _isSdk(extension),
        project: own,
        data: own || _isData(type),
        template: '@use{$name|${_import(extension)}}{context}.$member',
        type: type,
        group: 'BuildContext',
        inScope: inScope,
      );
    }
  }

  static bool _isSdk(Element element) {
    final String uri = element.library?.uri.toString() ?? '';
    return uri.startsWith('package:flutter/') || uri.startsWith('package:material_ui/') || uri.startsWith('package:cupertino_ui/');
  }

  static bool isSdkType(DartType type) => type is InterfaceType && (_isSdk(type.element) || type.element.library.uri.toString() == 'dart:ui');

  static bool _isProject(Element element, String projectPrefix) {
    final String uri = element.library?.uri.toString() ?? '';
    return uri.startsWith(projectPrefix) || uri.startsWith('file:');
  }

  static bool _isData(InterfaceType type) =>
      type.element.library.uri.toString() == 'dart:core' ||
      type.element.metadata.hasImmutable ||
      type.element.allSupertypes.any((InterfaceType t) => t.element.metadata.hasImmutable) ||
      type.element.library.uri.toString() == 'dart:ui';

  static String _import(Element element) => LibraryFamilyResolver.publicLibraryFor(element.library!.uri.toString());

  static DartType _nonNullable(InterfaceType type) => type.element.instantiate(
    typeArguments: type.typeArguments,
    nullabilitySuffix: NullabilitySuffix.none,
  );
}

/// Bindings from [ContextAccessor]s, and their objects' simple methods as
/// actions (`Navigator.of(context).pop()`, `Scaffold.of(context).openDrawer()`,
/// `Form.of(context).save()`, `FocusScope.of(context).unfocus()`).
class ContextAccessorSources implements BindingSourceProvider, EventActionProvider {
  const ContextAccessorSources();

  @override
  Iterable<ValueSource> sources(BindingEnvironment environment) sync* {
    final String? context = environment.scope.buildContext;
    if (context == null) return;
    final bool text = environment.targetIsText;
    // The app's own accessors first, then packages', then the SDK's — whose
    // hubs (Theme, MediaQuery…) come before the rest.
    final List<ContextAccessor> ordered = List<ContextAccessor>.of(environment.accessors)
      ..sort((ContextAccessor a, ContextAccessor b) => _rank(a).compareTo(_rank(b)));
    // A package's alias of an SDK hub (GetX `context.theme` = `Theme.of`).
    final Set<String> hubTypes = <String>{
      for (final ContextAccessor a in environment.accessors)
        if (a.sdk && _sdkHubs.contains(a.group) && !a.type.element!.library!.uri.toString().startsWith('dart:')) a.type.getDisplayString(),
    };
    for (final ContextAccessor accessor in ordered) {
      if (!accessor.data) continue;
      if (!accessor.sdk && hubTypes.contains(accessor.type.getDisplayString())) continue;
      // A package's getter returning SDK data (`context.textTheme`) is an
      // alias of what the SDK hubs already offer.
      if (!accessor.sdk && !accessor.project && ContextAccessorIndex.isSdkType(accessor.type)) continue;
      final bool sdkData = accessor.sdk || ContextAccessorIndex.isSdkType(accessor.type);
      // Framework strings (localizations, theme font names…) are not app
      // text, whether read through the SDK or a package's extension.
      if (text && sdkData) continue;
      // Component themes (`AppBarTheme.of`) are reachable through
      // `Theme.of(context).appBarTheme`; listing both doubles the list.
      if (accessor.sdk && accessor.group.endsWith('Theme') && !_sdkHubs.contains(accessor.group)) continue;
      final String template = accessor.template.replaceAll('{context}', context);
      yield ValueSource(
        template: template,
        label: TemplateRenderer.display(template),
        type: accessor.type,
        group: accessor.group,
        conversions: false,
        maxDepth: sdkData ? 2 : null,
        coreMembers: !sdkData,
      );
    }
  }

  static const List<String> _sdkHubs = <String>['Theme', 'MediaQuery', 'IconTheme', 'DefaultTextStyle'];

  static int _rank(ContextAccessor a) {
    if (!a.sdk && !ContextAccessorIndex.isSdkType(a.type)) return 0;
    if (!a.sdk) return 1;
    final int hub = _sdkHubs.indexOf(a.group);
    return hub >= 0 ? 2 + hub : 2 + _sdkHubs.length;
  }

  @override
  Iterable<StateAction> actions(BindingEnvironment environment) sync* {
    final String? context = environment.scope.buildContext;
    if (context == null) return;
    for (final ContextAccessor accessor in environment.accessors) {
      final DartType type = accessor.type;
      if (!accessor.inScope || type is! InterfaceType) continue;
      final String library = type.element.library.uri.toString();
      if (library.startsWith('dart:') || library.startsWith('package:flutter/src/rendering/')) continue;
      final String receiver = accessor.template.replaceAll('{context}', context);
      final Iterable<MethodElement> methods = environment.scope.isProjectElement(type.element)
          ? ProjectMethods.callable(type, environment.scope)
          : accessor.sdk
              ? _sdkCommands(type)
              : ProjectMethods.simple(type);
      for (final MethodElement method in methods) {
        final (String call, List<ActionArgument> arguments) = ProjectMethods.invocation(method);
        final String display = TemplateRenderer.display(receiver);
        yield StateAction(
          id: 'accessor:$display.${method.name}',
          label: '$display.${method.name}()',
          group: accessor.group,
          template: '$receiver.$call',
          arguments: arguments,
        );
      }
    }
  }

  /// User-level commands of an SDK object (`NavigatorState.pop`,
  /// `ScaffoldState.openDrawer`, `FormState.save`): declared by its own class,
  /// not overriding anything, and not one of the framework's callback /
  /// pipeline conventions (`did…`, `handle…`, `perform…`, `markNeeds…`…).
  static Iterable<MethodElement> _sdkCommands(InterfaceType type) sync* {
    final Set<String> inherited = <String>{
      for (final InterfaceType t in type.allSupertypes)
        for (final MethodElement m in t.methods)
          if (m.name != null) m.name!,
    };
    for (final MethodElement method in ProjectMethods.simple(type)) {
      final String name = method.name!;
      if (method.enclosingElement != type.element || inherited.contains(name)) continue;
      if (_frameworkConvention.hasMatch(name)) continue;
      yield method;
    }
  }

  static final RegExp _frameworkConvention = RegExp(r'^(did|handle|perform|markNeeds|schedule|flush|visit|attach|detach|debug|reassemble)');
}
