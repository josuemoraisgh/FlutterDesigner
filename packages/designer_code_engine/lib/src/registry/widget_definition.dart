/// Where a palette entry comes from.
import 'widget_classifier.dart';

enum WidgetSource { sdk, project, package }

/// Where a class is declared (project and workspace widgets).
class SourcePosition {
  const SourcePosition({required this.path, required this.line, required this.column});

  final String path;
  final int line;
  final int column;

  Map<String, Object?> toJson() => <String, Object?>{'path': path, 'line': line, 'column': column};
}

/// A required constructor argument that has no safe design-time default; the
/// IDE must ask the user for an expression before inserting the widget.
class RequiredInput {
  const RequiredInput({required this.name, required this.type, this.documentation});

  final String name;
  final String type;
  final String? documentation;

  Map<String, Object?> toJson() => <String, Object?>{'name': name, 'type': type, 'documentation': ?documentation};
}

/// Metadata describing how a widget appears and is instantiated in the
/// designer. Produced by providers (SDK catalog, analyzer autodiscovery,
/// `flutter_designer.yaml` metadata); consumed by the palette and by the
/// insert/wrap operations.
///
/// Templates are Dart expressions where class references are written as
/// `@{ClassName}` (or `@{ClassName|importId}`); they are qualified per target
/// file so imports and prefixes are always correct.
class WidgetDefinition {
  const WidgetDefinition({
    required this.id,
    required this.className,
    required this.displayName,
    required this.category,
    required this.group,
    required this.source,
    required this.importId,
    this.constructor,
    this.template,
    this.constCapable = false,
    this.wrapTemplate,
    this.defaultSlot,
    this.icon,
    this.description,
    this.keywords = const <String>[],
    this.package,
    this.requiredInputs = const <RequiredInput>[],
    this.hiddenProperties = const <String>[],
    this.importantProperties = const <String>[],
    this.declaringLibrary,
    this.designTimeArguments = const <String, String>{},
    this.kind = WidgetKind.component,
    this.location,
    this.supertypes = const <String>[],
  });

  /// Role of the widget (§5): only some kinds go to the palette's main lists.
  final WidgetKind kind;

  /// Declaration of the class (project / workspace packages).
  final SourcePosition? location;

  /// Superclasses up to the framework class (`BaseCard`, `StatelessWidget`).
  final List<String> supertypes;

  /// Design-time data (§35): expressions for required inputs, used to render
  /// previews and suggested when inserting. Never inserted silently.
  final Map<String, String> designTimeArguments;

  /// Template with design-time data substituted (null if inputs remain).
  String? get previewTemplate {
    final String? t = template;
    if (t == null) return null;
    if (requiredInputs.any((RequiredInput i) => !designTimeArguments.containsKey(i.name))) return null;
    return t.replaceAllMapped(
      RegExp(r'@input\{([A-Za-z_$][A-Za-z0-9_$]*)\}'),
      (Match m) => qualifyTypeNames(designTimeArguments[m.group(1)!]!, importId),
    );
  }

  /// Turns bare type names of a design-time expression (outside string
  /// literals) into `@{Name|importId}` placeholders, so they are imported and
  /// prefixed correctly wherever the expression is rendered. Explicit
  /// `@{…}` placeholders are kept as written.
  static String qualifyTypeNames(String expression, String importId) {
    final StringBuffer out = StringBuffer();
    String? quote;
    int i = 0;
    while (i < expression.length) {
      final String c = expression[i];
      if (quote != null) {
        out.write(c);
        if (c == '\\' && i + 1 < expression.length) {
          out.write(expression[i + 1]);
          i += 2;
          continue;
        }
        if (c == quote) quote = null;
        i++;
        continue;
      }
      if (c == "'" || c == '"') {
        quote = c;
        out.write(c);
        i++;
        continue;
      }
      if (c == '@' && expression.startsWith('@{', i)) {
        final int end = expression.indexOf('}', i);
        out.write(expression.substring(i, end + 1));
        i = end + 1;
        continue;
      }
      final Match? word = RegExp(r'[A-Za-z_$][A-Za-z0-9_$]*').matchAsPrefix(expression, i);
      if (word != null) {
        final String name = word.group(0)!;
        final bool member = i > 0 && expression[i - 1] == '.';
        out.write(!member && RegExp(r'^[A-Z]').hasMatch(name) ? '@{$name|$importId}' : name);
        i = word.end;
        continue;
      }
      out.write(c);
      i++;
    }
    return out.toString();
  }

  /// Stable id: `sdk:Text`, `project:ClienteCard`, `package:fl_chart:LineChart`.
  final String id;
  final String className;

  /// Named constructor used by default (`builder` for `ListView.builder`).
  final String? constructor;
  final String displayName;
  final String category;

  /// Top-level palette group: `Flutter SDK`, `Project`, or `Packages`.
  final String group;
  final WidgetSource source;

  /// Library family (`flutter:widgets`/`flutter:material`/`flutter:cupertino`)
  /// or a concrete public import URI.
  final String importId;

  /// Instantiation template; null when built on demand from the constructor
  /// signature (project/package widgets).
  final String? template;

  /// The template's root call may be prefixed with `const` when inserted in a
  /// non-const context.
  final bool constCapable;

  /// Template wrapping an existing widget, with `$child` placeholder.
  final String? wrapTemplate;

  /// Slot that receives dropped children by default (`child`, `children`, `body`…).
  final String? defaultSlot;
  final String? icon;
  final String? description;
  final List<String> keywords;
  final String? package;
  final List<RequiredInput> requiredInputs;
  final List<String> hiddenProperties;
  final List<String> importantProperties;

  /// Declaring library URI (set by analyzer-based providers).
  final String? declaringLibrary;

  WidgetDefinition copyWith({
    String? template,
    bool? constCapable,
    List<RequiredInput>? requiredInputs,
    String? category,
    String? displayName,
    String? icon,
    String? description,
    String? defaultSlot,
    String? wrapTemplate,
    List<String>? hiddenProperties,
    List<String>? importantProperties,
    Map<String, String>? designTimeArguments,
  }) => WidgetDefinition(
    id: id,
    className: className,
    constructor: constructor,
    displayName: displayName ?? this.displayName,
    category: category ?? this.category,
    group: group,
    source: source,
    importId: importId,
    template: template ?? this.template,
    constCapable: constCapable ?? this.constCapable,
    wrapTemplate: wrapTemplate ?? this.wrapTemplate,
    defaultSlot: defaultSlot ?? this.defaultSlot,
    icon: icon ?? this.icon,
    description: description ?? this.description,
    keywords: keywords,
    package: package,
    requiredInputs: requiredInputs ?? this.requiredInputs,
    hiddenProperties: hiddenProperties ?? this.hiddenProperties,
    importantProperties: importantProperties ?? this.importantProperties,
    declaringLibrary: declaringLibrary,
    designTimeArguments: designTimeArguments ?? this.designTimeArguments,
    kind: kind,
    location: location,
    supertypes: supertypes,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'className': className,
    'constructor': constructor,
    'displayName': displayName,
    'category': category,
    'group': group,
    'source': source.name,
    'importId': importId,
    'package': ?package,
    'template': ?template,
    'canWrap': wrapTemplate != null,
    'defaultSlot': ?defaultSlot,
    'icon': ?icon,
    'description': ?description,
    'keywords': keywords,
    'requiredInputs': <Map<String, Object?>>[
      for (final RequiredInput i in requiredInputs) <String, Object?>{...i.toJson(), 'suggestion': ?designTimeArguments[i.name]},
    ],
    'hasPreview': previewTemplate != null,
    'hiddenProperties': hiddenProperties,
    'importantProperties': importantProperties,
    'kind': kind.name,
    'location': ?location?.toJson(),
    'supertypes': supertypes,
  };
}

/// Supplies definitions to the registry (open/closed: new sources of widgets
/// are new providers).
abstract interface class WidgetProvider {
  String get name;

  Future<List<WidgetDefinition>> definitions();
}
