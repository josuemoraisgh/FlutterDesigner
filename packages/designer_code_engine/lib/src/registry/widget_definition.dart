/// Where a palette entry comes from.
enum WidgetSource { sdk, project, package }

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
  });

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
    'requiredInputs': <Map<String, Object?>>[for (final RequiredInput i in requiredInputs) i.toJson()],
    'hiddenProperties': hiddenProperties,
    'importantProperties': importantProperties,
  };
}

/// Supplies definitions to the registry (open/closed: new sources of widgets
/// are new providers).
abstract interface class WidgetProvider {
  String get name;

  Future<List<WidgetDefinition>> definitions();
}
