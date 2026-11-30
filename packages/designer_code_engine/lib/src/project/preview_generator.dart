import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';
import 'package:path/path.dart' as p;

import '../analysis/analysis_workspace.dart';
import '../edits/name_qualifier.dart';
import '../edits/validation.dart';
import '../registry/template_builder.dart';
import '../registry/widget_definition.dart';
import '../registry/widget_registry.dart';
import '../values/value_codec.dart';
import 'project_info.dart';

/// Generates `.dart_tool/flutter_designer/palette_previews.dart`: one factory
/// per palette template, so the running app can render *real* previews of
/// widgets before they are inserted (Flutter renders them, with the app's
/// theme). The file is validated with the analyzer and entries that would not
/// compile are dropped, so a bad template can never break the app build.
class PreviewGenerator {
  PreviewGenerator({required this.workspace, required this.project, required this.registry});

  final AnalysisWorkspace workspace;
  final ProjectInfo project;
  final WidgetRegistry registry;

  static const String relativePath = '.dart_tool/flutter_designer/palette_previews.dart';

  /// Classes that only lay out inside a specific parent.
  static const Map<String, String> _hosts = <String, String>{
    'Expanded': 'Row',
    'Flexible': 'Row',
    'Spacer': 'Row',
    'Positioned': 'Stack',
  };

  String get path => p.normalize(p.join(project.root, relativePath));

  /// `.dart_tool` is outside the analyzed context; the content only uses
  /// `package:` imports, so it is validated as an in-memory overlay at a
  /// virtual path inside `lib/` (never written there).
  String get _validationPath => p.normalize(p.join(project.root, 'lib', '__flutter_designer_previews__.dart'));

  Future<Map<String, Object?>> generate({bool write = true}) async {
    final List<WidgetDefinition> candidates = <WidgetDefinition>[
      for (final WidgetDefinition d in await registry.all())
        if (d.previewTemplate != null) d,
    ]..sort((WidgetDefinition a, WidgetDefinition b) => a.id.compareTo(b.id));

    List<WidgetDefinition> included = candidates;
    final Set<String> nonConst = <String>{};
    final List<String> dropped = <String>[];
    final List<String> problems = <String>[];
    String content = '';
    for (int attempt = 0; attempt < 6; attempt++) {
      final _Rendered rendered = _render(included, nonConst);
      content = rendered.content;
      final List<Diagnostic> errors = await workspace.withContent(_validationPath, content, () async {
        final ResolvedUnitResult unit = await workspace.resolve(_validationPath);
        return EditValidator.errorsOf(unit);
      });
      if (errors.isEmpty) break;
      problems.addAll(errors.take(5).map((Diagnostic e) => '${e.diagnosticCode.lowerCaseName}: ${e.message}'));
      String? entryAt(int offset) {
        for (final MapEntry<String, (int, int)> entry in rendered.ranges.entries) {
          if (offset >= entry.value.$1 && offset < entry.value.$2) return entry.key;
        }
        return null;
      }

      // Const problems: retry those entries without `const` instead of dropping them.
      final Set<String> constIssues = <String>{
        for (final Diagnostic e in errors)
          if (e.diagnosticCode.lowerCaseName.startsWith('const_') && !nonConst.contains(entryAt(e.offset))) ?entryAt(e.offset),
      };
      if (constIssues.isNotEmpty) {
        nonConst.addAll(constIssues);
        continue;
      }
      final Set<String> bad = <String>{for (final Diagnostic e in errors) ?entryAt(e.offset)};
      if (bad.isEmpty) {
        // Error outside any entry (imports/host): give up on previews safely.
        dropped.addAll(included.map((WidgetDefinition d) => d.id));
        included = const <WidgetDefinition>[];
        content = _render(included, nonConst).content;
        break;
      }
      dropped.addAll(bad);
      included = included.where((WidgetDefinition d) => !bad.contains(d.id)).toList();
    }
    if (write) {
      final File file = File(path);
      file.parent.createSync(recursive: true);
      if (!file.existsSync() || file.readAsStringSync() != content) file.writeAsStringSync(content);
    }
    return <String, Object?>{
      'path': path,
      'count': included.length,
      'ids': <String>[for (final WidgetDefinition d in included) d.id],
      'dropped': dropped,
      'validated': true,
      'problems': problems,
    };
  }

  _Rendered _render(List<WidgetDefinition> definitions, Set<String> nonConst) {
    final _PrefixingQualifier names = _PrefixingQualifier(LibraryFamilyResolver(project));
    final StringBuffer entries = StringBuffer();
    final Map<String, (int, int)> ranges = <String, (int, int)>{};
    final List<(String, int, int)> relative = <(String, int, int)>[];
    for (final WidgetDefinition d in definitions) {
      String body = TemplateRenderer.render(d.previewTemplate!, names, defaultImportId: d.importId);
      if (d.constCapable && d.requiredInputs.isEmpty && !nonConst.contains(d.id)) body = 'const $body';
      final String? host = _hosts[d.className];
      if (host != null) {
        body = '${names.qualify(host, importId: 'flutter:widgets')}(children: <${names.qualify('Widget', importId: 'flutter:widgets')}>[$body])';
      }
      final int start = entries.length;
      entries.writeln("  '${d.id.replaceAll("'", r"\'")}': () => $body,");
      relative.add((d.id, start, entries.length));
    }
    final String material = names.qualify('Material', importId: 'flutter:material');
    final String transparency = names.qualify('MaterialType', importId: 'flutter:material');
    final String widget = names.qualify('Widget', importId: 'flutter:widgets');
    final String buildContext = names.qualify('BuildContext', importId: 'flutter:widgets');
    final String themeClass = names.qualify('Theme', importId: 'flutter:material');
    final String textStyle = names.qualify('TextStyle', importId: 'flutter:widgets');
    final String color = names.qualify('Color', importId: 'flutter:widgets');
    final String header = '''
// GENERATED BY FLUTTER DESIGNER - DO NOT EDIT.
//
// Palette previews for the debug-only designer runtime: one factory per
// palette template, rendered offscreen by the running app on demand.
// ignore_for_file: type=lint, deprecated_member_use

${names.imports.entries.map((MapEntry<String, String> e) => "import '${e.key}' as ${e.value};").join('\n')}

/// Wraps previews in a Material surface (text fields, ink, etc.).
$widget designerPreviewHost($widget child) => $material(type: $transparency.transparency, child: child);

/// Snapshot of the app's ThemeData for the designer's theme inspector.
Map<String, Object?> designerThemeSnapshot($buildContext context) {
  final theme = $themeClass.of(context);
  final scheme = theme.colorScheme;
  int argb($color c) => c.toARGB32();
  Map<String, Object?>? style($textStyle? s) =>
      s == null ? null : <String, Object?>{'size': s.fontSize, 'weight': s.fontWeight?.value, 'family': s.fontFamily, 'height': s.height};
  final text = theme.textTheme;
  return <String, Object?>{
    'useMaterial3': theme.useMaterial3,
    'brightness': theme.brightness.name,
    'colorScheme': <String, Object?>{
      'primary': argb(scheme.primary),
      'onPrimary': argb(scheme.onPrimary),
      'primaryContainer': argb(scheme.primaryContainer),
      'onPrimaryContainer': argb(scheme.onPrimaryContainer),
      'secondary': argb(scheme.secondary),
      'onSecondary': argb(scheme.onSecondary),
      'secondaryContainer': argb(scheme.secondaryContainer),
      'tertiary': argb(scheme.tertiary),
      'tertiaryContainer': argb(scheme.tertiaryContainer),
      'error': argb(scheme.error),
      'onError': argb(scheme.onError),
      'surface': argb(scheme.surface),
      'onSurface': argb(scheme.onSurface),
      'onSurfaceVariant': argb(scheme.onSurfaceVariant),
      'surfaceContainerHighest': argb(scheme.surfaceContainerHighest),
      'outline': argb(scheme.outline),
      'outlineVariant': argb(scheme.outlineVariant),
      'inverseSurface': argb(scheme.inverseSurface),
      'inversePrimary': argb(scheme.inversePrimary),
    },
    'textTheme': <String, Object?>{
      'displayLarge': style(text.displayLarge),
      'headlineMedium': style(text.headlineMedium),
      'titleLarge': style(text.titleLarge),
      'titleMedium': style(text.titleMedium),
      'bodyLarge': style(text.bodyLarge),
      'bodyMedium': style(text.bodyMedium),
      'labelLarge': style(text.labelLarge),
      'bodySmall': style(text.bodySmall),
    },
  };
}

final Map<String, $widget Function()> designerPreviews = <String, $widget Function()>{
''';
    final String content = '$header$entries};\n';
    for (final (String id, int start, int end) in relative) {
      ranges[id] = (header.length + start, header.length + end);
    }
    return _Rendered(content, ranges);
  }
}

class _Rendered {
  _Rendered(this.content, this.ranges);

  final String content;
  final Map<String, (int, int)> ranges;
}

/// Qualifies every class with a per-library prefix (no conflicts possible)
/// and records the imports to emit.
class _PrefixingQualifier implements NameQualifier {
  _PrefixingQualifier(this.families);

  final LibraryFamilyResolver families;

  /// Import URI -> prefix.
  final Map<String, String> imports = <String, String>{};

  @override
  String qualify(String className, {required String importId}) {
    final String uri = families.resolve(importId, const <String>[]);
    final String prefix = imports.putIfAbsent(uri, () => 'p${imports.length}');
    return '$prefix.$className';
  }

  @override
  void require(String name, {required String importId}) {
    // Extensions stay applicable through prefixed imports.
    final String uri = families.resolve(importId, const <String>[]);
    imports.putIfAbsent(uri, () => 'p${imports.length}');
  }
}
