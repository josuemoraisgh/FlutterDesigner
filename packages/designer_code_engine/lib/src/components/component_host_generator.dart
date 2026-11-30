import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/constant/value.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';
import 'package:path/path.dart' as p;

import '../analysis/analysis_workspace.dart';
import '../analysis/flutter_types.dart';
import '../binding/inference/state_apis.dart';
import '../binding/project_symbols.dart';
import '../edits/name_qualifier.dart';
import '../edits/validation.dart';
import '../engine_exception.dart';
import '../project/project_info.dart';
import '../registry/analyzer_widget_discovery.dart';
import '../registry/preview_annotation_provider.dart';
import '../registry/template_builder.dart';
import '../registry/widget_classifier.dart';
import 'component_config.dart';
import 'component_requirements.dart';
import 'host_environments.dart';
import 'preview_values.dart';

/// What to run in a Component Session.
class ComponentHostRequest {
  const ComponentHostRequest({
    required this.file,
    required this.name,
    this.environment = 'auto',
    this.scenario,
    this.arguments = const <String, String>{},
    this.constructor,
  });

  /// Library declaring the component (absolute path).
  final String file;

  /// Widget class, or a `@Preview` function.
  final String name;

  /// `auto`, or a [HostEnvironment] id.
  final String environment;

  /// Scenario name (§24); null = the default one.
  final String? scenario;

  /// Design-time arguments given now (parameter → Dart expression), on top
  /// of the configured ones.
  final Map<String, String> arguments;

  /// Named constructor to use (default: the unnamed one).
  final String? constructor;
}

/// Generates `.dart_tool/flutter_designer/component_main.dart`: a debug-only
/// entrypoint that runs ONE component in isolation (§10–§15) inside a host
/// environment, with the designer runtime installed (DESIGN mode, hot reload
/// and debug as in an application session). Nothing is written in `lib/`.
///
/// The host is validated by the analyzer before it is written; a component
/// that cannot be built (missing design-time values) or a host that would
/// not compile is reported instead of launched.
class ComponentHostGenerator {
  ComponentHostGenerator({
    required this.workspace,
    required this.project,
    required this.stateApis,
    HostEnvironments? environments,
  }) : environments = environments ?? HostEnvironments();

  final AnalysisWorkspace workspace;
  final ProjectInfo project;
  final Future<StateApis> Function(AnalysisSession session) stateApis;
  final HostEnvironments environments;

  static const String relativePath = '.dart_tool/flutter_designer/component_main.dart';

  String get path => p.normalize(p.join(project.root, relativePath));

  String get _validationPath => p.normalize(p.join(project.root, 'lib', '__flutter_designer_component__.dart'));

  Future<Map<String, Object?>> generate(ComponentHostRequest request, {bool write = true}) async {
    final String file = p.normalize(p.absolute(request.file));
    if (!File(file).existsSync()) throw EngineException('fileNotFound', 'No such file: $file');
    final ResolvedUnitResult unit = await workspace.resolve(file);
    final LibraryElement library = unit.libraryElement;
    final String libraryUri = library.uri.toString();
    final ComponentConfig config = ComponentConfig.load(project.root);
    final ProjectSymbols symbols = await ProjectSymbols.load(unit.session, project);
    final PreviewValues values = PreviewValues.standard(
      factories: config.factories,
      project: ProjectFactories.index(symbols.libraries),
    );

    final ClassElement? component = library.getClass(request.name);
    final TopLevelFunctionElement? previewFunction = component == null ? library.getTopLevelFunction(request.name) : null;
    if (component == null && (previewFunction == null || PreviewAnnotationProvider.previewAnnotation(previewFunction) == null)) {
      throw EngineException('componentNotFound', '${request.name} is not a widget class or @Preview function of $file');
    }
    if (component != null && (!FlutterTypes.isWidgetElement(component) || component.isAbstract)) {
      throw EngineException('notAComponent', '${request.name} is not a concrete widget class');
    }

    final List<ComponentScenario> scenarios = <ComponentScenario>[
      const ComponentScenario(name: 'Default'),
      ...?config.scenarios[request.name],
      if (component != null) ...await _previewScenarios(component, symbols, unit.session),
    ];
    final ComponentScenario? scenario = request.scenario == null || request.scenario == 'Default'
        ? scenarios.first
        : scenarios.where((ComponentScenario s) => s.name == request.scenario).firstOrNull;
    if (scenario == null) {
      throw EngineException('unknownScenario', 'No scenario "${request.scenario}" for ${request.name}');
    }

    // The component expression (a template) and how it was built.
    String expression;
    String? previewWrapper;
    WidgetKind kind = WidgetKind.component;
    Instantiation? built;
    final DartObject? annotation = scenario.preview != null
        ? null
        : (previewFunction == null ? null : PreviewAnnotationProvider.previewAnnotation(previewFunction));
    if (scenario.preview != null) {
      expression = '@{${scenario.preview!.function}|${scenario.preview!.library}}()';
      previewWrapper = await _previewWrapperOf(scenario.preview!, unit.session, symbols);
    } else if (previewFunction != null) {
      expression = '@{${previewFunction.name}|$libraryUri}()';
      previewWrapper = _wrapperFrom(annotation);
    } else {
      final ClassElement c = component!;
      final ConstructorElement? constructor = request.constructor == null
          ? AnalyzerWidgetDiscovery.preferredConstructor(c)
          : c.getNamedConstructor(request.constructor!);
      if (constructor == null || !constructor.isPublic) {
        throw EngineException('noConstructor', '${c.name} has no public constructor${request.constructor == null ? '' : ' ${request.constructor}'}');
      }
      kind = WidgetClassifier.classify(c, constructor, returnsScaffold: WidgetClassifier.returnsScaffold(c.name!, unit.unit));
      built = values.instantiate(
        c,
        constructor,
        importId: libraryUri,
        overrides: <String, String>{...?config.defaults[request.name], ...scenario.arguments, ...request.arguments},
      );
      expression = built.call;
    }

    final StateApis apis = await stateApis(unit.session);
    final List<ComponentRequirement> requirements = component == null ? const <ComponentRequirement>[] : ComponentRequirements.of(unit.unit, component, apis);
    final String requested = request.environment == 'auto' ? (config.environments[request.name] ?? 'auto') : request.environment;
    final HostEnvironment environment = requested == 'auto' ? environments.detect(library) : (environments.byId(requested) ?? (throw EngineException('unknownEnvironment', 'Unknown environment $requested (${environments.ids.join(', ')})')));

    final Map<String, Object?> info = <String, Object?>{
      'component': request.name,
      'file': file,
      'library': libraryUri,
      'kind': previewFunction != null ? 'preview' : kind.name,
      'environment': environment.id,
      'environments': <String>['auto', ...environments.ids],
      'scenario': scenario.name,
      'scenarios': <Object?>[for (final ComponentScenario s in scenarios) s.toJson()],
      'requirements': <Object?>[for (final ComponentRequirement r in requirements) r.toJson()],
      'wrappers': config.wrappers.length + (previewWrapper == null ? 0 : 1),
      ...?built?.toJson(),
      'path': path,
      'relativePath': relativePath,
      'runtimeDependencyPresent': project.dependsOn('flutter_designer_runtime'),
    };
    if (built != null && built.missing.isNotEmpty) {
      return <String, Object?>{...info, 'ok': false, 'reason': 'missingArguments'};
    }

    final bool screen = kind == WidgetKind.screen;
    // Validated without the runtime and palette imports: those belong to the
    // designer (the IDE adds the dev_dependency before launching); only the
    // component side can be wrong.
    String render(bool designer) => _render(
      request.name,
      p.relative(file, from: project.root).replaceAll(r'\', '/'),
      expression,
      environment,
      screen: screen,
      wrappers: config.wrappers,
      previewWrapper: previewWrapper,
      designer: designer,
    );
    final String validated = render(false);
    final List<Diagnostic> errors = await workspace.withContent(_validationPath, validated, () async {
      final ResolvedUnitResult result = await workspace.resolve(_validationPath);
      return EditValidator.errorsOf(result);
    });
    if (errors.isNotEmpty) {
      return <String, Object?>{
        ...info,
        'ok': false,
        'reason': 'invalidHost',
        'problems': <String>[for (final Diagnostic e in errors.take(8)) '${e.diagnosticCode.lowerCaseName}: ${e.message}'],
        'content': validated,
      };
    }
    final String content = render(true);
    if (write) {
      final File out = File(path);
      out.parent.createSync(recursive: true);
      if (!out.existsSync() || out.readAsStringSync() != content) out.writeAsStringSync(content);
    }
    return <String, Object?>{...info, 'ok': true, 'content': content};
  }

  String _render(
    String name,
    String relativeFile,
    String expression,
    HostEnvironment environment, {
    required bool screen,
    required List<HostWrapper> wrappers,
    required String? previewWrapper,
    required bool designer,
  }) {
    final PrefixingQualifier names = PrefixingQualifier(LibraryFamilyResolver(project));
    String w(String n) => names.qualify(n, importId: LibraryFamilyResolver.widgets);
    String component = TemplateRenderer.render(expression, names, defaultImportId: LibraryFamilyResolver.widgets);
    if (previewWrapper != null) {
      component = '${TemplateRenderer.render(previewWrapper, names, defaultImportId: LibraryFamilyResolver.widgets)}($component)';
    }
    // Wrappers listed first end up outermost.
    for (final HostWrapper wrapper in wrappers.reversed) {
      component = wrapper.template.replaceAll(r'$child', component);
    }
    final String root = environment.root(component, screen: screen, names: names);
    final String widget = w('Widget');
    final String stateless = w('StatelessWidget');
    final String context = w('BuildContext');
    final String runApp = w('runApp');
    final String rootUri = Uri.directory(project.root).toString();
    final String escapedName = name.replaceAll(r'$', r'\$');
    final Set<String> plainImports = <String>{for (final HostWrapper wrapper in wrappers) ...wrapper.imports};
    final String designerImports = designer
        ? "import 'package:flutter_designer_runtime/flutter_designer_runtime.dart' as designer;\nimport 'palette_previews.dart' as previews;\n"
        : '';
    final String binding = designer
        ? '''
  designer.DesignerBinding.ensureInitialized(
    projectRoots: const <String>['$rootUri'],
    previews: previews.designerPreviews,
    previewHost: previews.designerPreviewHost,
    themeSnapshot: previews.designerThemeSnapshot,
    component: '$escapedName',
  );
'''
        : '';
    return '''
// GENERATED BY FLUTTER DESIGNER - DO NOT EDIT.
//
// Component Session host: runs $name ($relativeFile) in isolation, in the
// "${environment.id}" environment, instead of your app's main(). Debug-only:
// it lives in .dart_tool, so it is never part of your app or its builds.
// ignore_for_file: type=lint, depend_on_referenced_packages, deprecated_member_use, unused_import

$designerImports${names.imports.entries.map((MapEntry<String, String> e) => "import '${e.key}' as ${e.value};").join('\n')}
${plainImports.map((String i) => "import '$i';").join('\n')}

void main() {
$binding  $runApp(const DesignerComponentHost());
}

/// Rebuilt on every hot reload, so edits to the component's arguments apply.
class DesignerComponentHost extends $stateless {
  const DesignerComponentHost({super.key});

  @override
  $widget build($context context) => $root;
}
''';
  }

  /// `@Preview` functions of the project whose body builds [component]
  /// (`return ClienteCard(...)` or `=> const ClienteCard(...)`): extra
  /// scenarios declared with Flutter's official annotation (§24, §46).
  Future<List<ComponentScenario>> _previewScenarios(ClassElement component, ProjectSymbols symbols, AnalysisSession session) async {
    final List<ComponentScenario> result = <ComponentScenario>[];
    for (final LibraryElement library in symbols.libraries) {
      for (final TopLevelFunctionElement f in library.topLevelFunctions) {
        final DartObject? annotation = PreviewAnnotationProvider.previewAnnotation(f);
        if (annotation == null || f.name == null) continue;
        if (f.formalParameters.any((FormalParameterElement p) => p.isRequired)) continue;
        if (await _builds(f, component.name!, session) != true) continue;
        result.add(ComponentScenario(
          name: annotation.getField('name')?.toStringValue() ?? f.name!,
          preview: (function: f.name!, library: library.uri.toString()),
        ));
      }
    }
    return result;
  }

  static Future<bool> _builds(TopLevelFunctionElement function, String className, AnalysisSession session) async {
    final String path = function.firstFragment.libraryFragment.source.fullName;
    final SomeParsedUnitResult parsed = session.getParsedUnit(path);
    if (parsed is! ParsedUnitResult) return false;
    for (final CompilationUnitMember member in parsed.unit.declarations) {
      if (member is! FunctionDeclaration || member.name.lexeme != function.name) continue;
      final FunctionBody body = member.functionExpression.body;
      Expression? returned;
      if (body is ExpressionFunctionBody) returned = body.expression;
      if (body is BlockFunctionBody) {
        returned = body.block.statements.whereType<ReturnStatement>().lastOrNull?.expression;
      }
      final Expression? e = returned?.unParenthesized;
      final String? name = switch (e) {
        InstanceCreationExpression() => e.constructorName.type.name.lexeme,
        MethodInvocation() when e.target == null => e.methodName.name,
        MethodInvocation() when e.target is SimpleIdentifier => (e.target! as SimpleIdentifier).name,
        _ => null,
      };
      return name == className;
    }
    return false;
  }

  Future<String?> _previewWrapperOf(({String function, String library}) preview, AnalysisSession session, ProjectSymbols symbols) async {
    for (final LibraryElement library in symbols.libraries) {
      if (library.uri.toString() != preview.library) continue;
      final TopLevelFunctionElement? f = library.getTopLevelFunction(preview.function);
      return f == null ? null : _wrapperFrom(PreviewAnnotationProvider.previewAnnotation(f));
    }
    return null;
  }

  /// `@Preview(wrapper: appWrapper)`: the official annotation's wrapper,
  /// a top-level or static function `Widget Function(Widget)`.
  static String? _wrapperFrom(DartObject? annotation) {
    final ExecutableElement? wrapper = annotation?.getField('wrapper')?.toFunctionValue();
    if (wrapper == null || wrapper.name == null) return null;
    final Element? owner = wrapper.enclosingElement;
    final String uri = wrapper.library.uri.toString();
    return owner is InterfaceElement ? '@{${owner.name}|$uri}.${wrapper.name}' : '@{${wrapper.name}|$uri}';
  }
}

