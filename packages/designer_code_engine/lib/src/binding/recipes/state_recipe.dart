import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:yaml/yaml.dart';

import '../../analysis/flutter_types.dart';
import '../../engine_exception.dart';

/// A class reference written in a recipe: `Name@package` with alternatives
/// separated by `|` (`ChangeNotifier@flutter|listen`, `Stream@dart:async`).
/// Matches by name and declaring package, so internal reorganizations of a
/// package do not break recipes.
abstract final class TypeRefSpec {
  static ClassRef parse(String spec) {
    final int at = spec.indexOf('@');
    if (at <= 0 || at == spec.length - 1) {
      throw EngineException('invalidRecipe', 'Type reference "$spec" must be Name@package (e.g. ChangeNotifier@flutter|listen).');
    }
    final String name = spec.substring(0, at);
    final List<String> locations = <String>[
      for (final String p in spec.substring(at + 1).split('|'))
        if (p.trim().isNotEmpty) p.trim().startsWith('dart:') ? p.trim() : 'package:${p.trim()}/',
    ];
    return ClassRef.movable(locations.first, name, alsoIn: locations.skip(1).toList());
  }
}

/// A type computed from a recipe subject:
///  * `T`: the subject's own type;
///  * `Name@pkg#N`: the N-th type argument of the subject's supertype `Name`
///    (`BlocBase@bloc#0` is a bloc's state type);
///  * `member:name` / `member:name#N`: the type of the subject's getter
///    `name` (or its N-th type argument): `member:notifier#0` is a Riverpod
///    provider's notifier class.
class TypeExpr {
  const TypeExpr._(this.source, {this.supertype, this.member, this.index});

  factory TypeExpr.parse(String source) {
    final String text = source.trim();
    if (text == 'T') return const TypeExpr._('T');
    final List<String> parts = text.split('#');
    final int? index = parts.length > 1 ? int.tryParse(parts[1]) : null;
    if (parts.length > 1 && index == null) throw EngineException('invalidRecipe', 'Bad type expression "$source".');
    if (parts.first.startsWith('member:')) return TypeExpr._(text, member: parts.first.substring(7), index: index);
    return TypeExpr._(text, supertype: TypeRefSpec.parse(parts.first), index: index ?? 0);
  }

  static const TypeExpr subject = TypeExpr._('T');

  final String source;
  final ClassRef? supertype;
  final String? member;
  final int? index;

  DartType? evaluate(DartType subjectType, LibraryElement library) {
    if (supertype == null && member == null) return subjectType;
    if (supertype != null) {
      final InterfaceType? match = FlutterTypes.asSupertype(subjectType, supertype!);
      final int i = index ?? 0;
      return match == null || match.typeArguments.length <= i ? null : match.typeArguments[i];
    }
    if (subjectType is! InterfaceType) return null;
    final DartType? type = subjectType.lookUpGetter(member!, library)?.returnType;
    if (index == null || type is! InterfaceType) return type;
    return type.typeArguments.length > index! ? type.typeArguments[index!] : type;
  }
}

/// Where a recipe's subjects (the state objects it binds to or acts on)
/// come from.
sealed class SubjectSelector {
  const SubjectSelector();

  static SubjectSelector parse(Object? yaml) {
    if (yaml is! Map) throw EngineException('invalidRecipe', 'A subject selector must be a map, got $yaml.');
    final Object? provided = yaml['provided'];
    if (provided is Map) return ProvidedSubjects(_strings(provided['packages']), via: _strings(provided['via']));
    if (provided != null) return ProvidedSubjects(_strings(provided));
    if (yaml['extends'] != null) return ClassSubjects(TypeRefSpec.parse('${yaml['extends']}'));
    if (yaml['variables'] != null) return VariableSubjects(TypeRefSpec.parse('${yaml['variables']}'));
    if (yaml['scope'] != null) return ScopeSubjects(TypeRefSpec.parse('${yaml['scope']}'));
    throw EngineException('invalidRecipe', 'Unknown subject selector $yaml (use provided, extends, variables or scope).');
  }
}

/// Types the app hands to "provider-like" APIs of [packages]: type arguments
/// of their generic widgets taking `create:`/`value:` (`Provider<T>`,
/// `BlocProvider<T>`…) and of their generic methods (`registerSingleton<T>`,
/// `Get.put<T>`), found in the project's code.
class ProvidedSubjects extends SubjectSelector {
  const ProvidedSubjects(this.packages, {this.via = const <String>[]});

  final List<String> packages;

  /// Only registrations made through these classes (`Scoped` vs
  /// `ModularContext` in flutter_modular 7); empty: any.
  final List<String> via;

  /// Keys of [ProvidedTypes] results this selector reads.
  Iterable<String> get keys sync* {
    for (final String package in packages) {
      if (via.isEmpty) {
        yield package;
      } else {
        for (final String cls in via) {
          yield '$package/$cls';
        }
      }
    }
  }
}

/// Non-abstract project classes that are subtypes of [type].
class ClassSubjects extends SubjectSelector {
  const ClassSubjects(this.type);

  final ClassRef type;
}

/// Project top-level variables whose type is a subtype of [type].
class VariableSubjects extends SubjectSelector {
  const VariableSubjects(this.type);

  final ClassRef type;
}

/// Values visible at the widget (fields, locals, top-level) of [type].
class ScopeSubjects extends SubjectSelector {
  const ScopeSubjects(this.type);

  final ClassRef type;
}

/// How a recipe reads a subject's value for binding.
class RecipeBinding {
  const RecipeBinding({required this.expr, required this.type, this.label, this.nullable = false, this.reactive = true, this.note});

  /// Template: `{context}`, `{ref}`, `{T}`, `{V}`, `{x}`, `{subject}`,
  /// `{value}` plus `@{Name|import}` / `@use{Name|import}` placeholders.
  final String expr;
  final TypeExpr type;

  /// What the user reads (template), when [expr] is not self-explanatory
  /// (`{x}.value` for a ValueListenableBuilder variable).
  final String? label;
  final bool nullable;
  final bool reactive;
  final String? note;
}

/// A fixed action of a recipe (`ref.invalidate(p)`).
class RecipeCustomAction {
  const RecipeCustomAction({required this.id, required this.label, required this.expr});

  final String id;
  final String label;
  final String expr;
}

/// A bloc-style event: `{expr}` with `{event}` = a concrete subtype of
/// [of], created with its required arguments.
class RecipeEvents {
  const RecipeEvents({required this.of, required this.expr});

  final TypeExpr of;
  final String expr;
}

class RecipeActions {
  const RecipeActions({this.methods, this.receiver = TypeExpr.subject, this.events, this.mutate, this.custom = const <RecipeCustomAction>[]});

  /// Template with `{call}` = `method(args)`, for the project-declared
  /// methods of [receiver].
  final String? methods;
  final TypeExpr receiver;
  final RecipeEvents? events;

  /// Settable member of the subject (`value`): toggle / increment / set.
  final String? mutate;
  final List<RecipeCustomAction> custom;
}

/// A declarative description of one state-management approach (§32):
/// where its state objects are, how a widget reads them reactively and how
/// events change them, written as the Dart its documentation shows. Data,
/// not code: the project and packages add or override recipes in
/// `flutter_designer.yaml`.
class StateRecipe {
  const StateRecipe({
    required this.id,
    required this.label,
    required this.packages,
    required this.subjects,
    this.versions = const <String, String>{},
    this.exclude = const <ClassRef>[],
    this.requiresContext = false,
    this.requiresRef,
    this.binding,
    this.wrap,
    this.fresh = 'value',
    this.actions = const RecipeActions(),
    this.origin = 'built-in',
  });

  factory StateRecipe.fromYaml(Object? yaml, {required String origin}) {
    if (yaml is! Map) throw EngineException('invalidRecipe', 'A state recipe must be a map ($origin).');
    final String? id = yaml['id'] as String?;
    if (id == null || id.isEmpty) throw EngineException('invalidRecipe', 'A state recipe needs an id ($origin).');
    final Object? requires = yaml['requires'];
    final List<Object?> requirements = requires is List ? requires : <Object?>[?requires];
    String? ref;
    bool context = false;
    for (final Object? r in requirements) {
      if (r == 'context') context = true;
      if (r is Map && r['ref'] != null) ref = '${r['ref']}';
    }
    final Object? bind = yaml['bind'];
    final Object? actions = yaml['actions'];
    final Object? subjects = yaml['subjects'];
    return StateRecipe(
      id: id,
      label: (yaml['label'] as String?) ?? id,
      packages: _strings(yaml['packages']),
      versions: <String, String>{
        if (yaml['versions'] is Map)
          for (final MapEntry<dynamic, dynamic> e in (yaml['versions'] as Map).entries) '${e.key}': '${e.value}',
      },
      subjects: <SubjectSelector>[
        for (final Object? s in subjects is List ? subjects : <Object?>[subjects]) SubjectSelector.parse(s),
      ],
      exclude: <ClassRef>[for (final String e in _strings(yaml['exclude'])) TypeRefSpec.parse(e)],
      requiresContext: context,
      requiresRef: ref == null ? null : TypeRefSpec.parse(ref),
      binding: bind is String
          ? RecipeBinding(expr: bind, type: TypeExpr.subject)
          : bind is Map
              ? RecipeBinding(
                  expr: '${bind['expr']}',
                  type: bind['type'] == null ? TypeExpr.subject : TypeExpr.parse('${bind['type']}'),
                  label: bind['label'] as String?,
                  nullable: bind['nullable'] == true,
                  reactive: bind['reactive'] != false,
                  note: bind['note'] as String?,
                )
              : null,
      wrap: yaml['wrap'] as String?,
      fresh: (yaml['fresh'] as String?) ?? 'value',
      actions: actions is Map
          ? RecipeActions(
              methods: actions['methods'] as String?,
              receiver: actions['receiver'] == null ? TypeExpr.subject : TypeExpr.parse('${actions['receiver']}'),
              events: actions['events'] is Map
                  ? RecipeEvents(of: TypeExpr.parse('${(actions['events'] as Map)['of']}'), expr: '${(actions['events'] as Map)['expr']}')
                  : null,
              mutate: actions['mutate'] as String?,
              custom: <RecipeCustomAction>[
                for (final Object? c in (actions['custom'] as List?) ?? const <Object?>[])
                  if (c is Map) RecipeCustomAction(id: '${c['id']}', label: '${c['label']}', expr: '${c['expr']}'),
              ],
            )
          : const RecipeActions(),
      origin: origin,
    );
  }

  final String id;
  final String label;

  /// Enabled when the project depends on any of these (`flutter`: always).
  final List<String> packages;

  /// Version constraints on resolved packages (`flutter_modular: ">=7.0.0"`):
  /// recipes for different API generations of one package.
  final Map<String, String> versions;
  final List<SubjectSelector> subjects;

  /// Subject types left to another recipe (ValueNotifier is a Listenable).
  final List<ClassRef> exclude;
  final bool requiresContext;

  /// A handle of this type must be visible (`WidgetRef ref`).
  final ClassRef? requiresRef;
  final RecipeBinding? binding;

  /// Widget that makes the binding rebuild (`Obx(() => $child)`), or null.
  final String? wrap;

  /// Base name of the `{value}` variable introduced by [wrap].
  final String fresh;
  final RecipeActions actions;

  /// `built-in`, `package:<name>` or `project`.
  final String origin;

  Map<String, Object?> toJson() => <String, Object?>{'id': id, 'label': label, 'packages': packages, 'origin': origin};
}

List<String> _strings(Object? yaml) => switch (yaml) {
  null => const <String>[],
  String() => <String>[yaml],
  YamlList() || List() => <String>[for (final Object? e in yaml as List<Object?>) '$e'],
  _ => <String>['$yaml'],
};
