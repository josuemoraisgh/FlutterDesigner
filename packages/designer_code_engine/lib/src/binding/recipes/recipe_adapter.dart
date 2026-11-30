import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../../analysis/flutter_types.dart';
import '../../edits/name_qualifier.dart';
import '../../registry/template_builder.dart';
import '../binding_model.dart';
import '../binding_scope.dart';
import '../state_actions.dart';
import 'state_recipe.dart';

/// One state object a recipe works with: a provided/project class (`{T}`),
/// a project top-level variable (`{V}`) or a value in scope (`{x}`).
class RecipeSubject {
  RecipeSubject.type(InterfaceType type)
    : this._(type, name: type.element.name!, placeholder: _placeholder(type.element), kind: 'T');

  RecipeSubject.variable(TopLevelVariableElement variable)
    : this._(variable.type, name: variable.name!, placeholder: _placeholder(variable), kind: 'V');

  RecipeSubject.scope(ScopeValue value) : this._(value.type, name: value.expression, placeholder: value.expression, kind: 'x');

  RecipeSubject._(this.type, {required this.name, required this.placeholder, required this.kind});

  final DartType type;

  /// Display name (`CartModel`, `counterProvider`, `cliques`).
  final String name;

  /// What templates receive: `@{Name|import}` or a plain expression.
  final String placeholder;

  /// `T`, `V` or `x`.
  final String kind;

  static String _placeholder(Element element) =>
      '@{${element.name}|${LibraryFamilyResolver.publicLibraryFor(element.library!.uri.toString())}}';
}

/// Interprets a [StateRecipe]: the single adapter behind every
/// state-management approach (SDK, provider, bloc, Riverpod, GetX, MobX,
/// signals, get_it, or one the project declares).
class RecipeAdapter implements BindingSourceProvider, EventActionProvider {
  const RecipeAdapter(this.recipe);

  final StateRecipe recipe;

  String get id => recipe.id;

  @override
  Iterable<ValueSource> sources(BindingEnvironment environment) sync* {
    final RecipeBinding? binding = recipe.binding;
    final Map<String, String>? handles = _handles(environment.scope);
    if (binding == null || handles == null) return;
    for (final RecipeSubject subject in subjects(environment)) {
      final DartType? type = binding.type.evaluate(subject.type, environment.scope.library);
      if (type == null) continue;
      final String variable = environment.scope.freshName(recipe.fresh);
      final ReactiveWrap? wrap = _wrap(environment.scope, subject, handles, variable);
      final String template = fill(binding.expr, subject, handles, value: variable);
      yield ValueSource(
        template: template,
        label: binding.label == null
            ? TemplateRenderer.display(template)
            : TemplateRenderer.display(fill(binding.label!, subject, handles, value: variable)),
        type: type,
        nullable: binding.nullable,
        group: recipe.label,
        reactive: binding.reactive,
        note: binding.note,
        wrap: wrap,
      );
    }
  }

  @override
  Iterable<StateAction> actions(BindingEnvironment environment) sync* {
    final Map<String, String>? handles = _handles(environment.scope);
    if (handles == null) return;
    final BindingScope scope = environment.scope;
    final RecipeActions actions = recipe.actions;
    for (final RecipeSubject subject in subjects(environment)) {
      final String methods = actions.methods ?? '';
      final DartType? receiver = actions.methods == null ? null : actions.receiver.evaluate(subject.type, scope.library);
      if (receiver is InterfaceType) {
        for (final MethodElement method in ProjectMethods.callable(receiver, scope)) {
          final (String call, List<ActionArgument> arguments) = ProjectMethods.invocation(method);
          yield StateAction(
            id: '${recipe.id}:${subject.name}.${method.name}',
            label: '${subject.name}.${method.name}()',
            group: recipe.label,
            template: fill(methods, subject, handles, call: call),
            arguments: arguments,
          );
        }
      }
      final RecipeEvents? events = actions.events;
      final DartType? eventBase = events?.of.evaluate(subject.type, scope.library);
      if (events != null && eventBase is InterfaceType) {
        for (final InterfaceElement candidate in environment.symbols.classes) {
          if (candidate is! ClassElement || candidate.isAbstract || candidate.isSealed) continue;
          if (candidate != eventBase.element && !candidate.allSupertypes.any((InterfaceType t) => t.element == eventBase.element)) continue;
          final ConstructorElement? constructor = candidate.unnamedConstructor;
          if (constructor == null) continue;
          final (String args, List<ActionArgument> arguments) = ProjectMethods.arguments(constructor.formalParameters);
          final String created = '${constructor.isConst && arguments.isEmpty ? 'const ' : ''}${RecipeSubject._placeholder(candidate)}($args)';
          yield StateAction(
            id: '${recipe.id}:${subject.name}.add:${candidate.name}',
            label: '${subject.name}.add(${candidate.name}())',
            group: recipe.label,
            template: fill(events.expr, subject, handles, event: created),
            arguments: arguments,
          );
        }
      }
      final String? member = actions.mutate;
      if (member != null && subject.type is InterfaceType) {
        final SetterElement? setter = (subject.type as InterfaceType).lookUpSetter(member, scope.library);
        final DartType? valueType = setter?.formalParameters.firstOrNull?.type;
        if (valueType != null) {
          yield* Mutations.of(
            target: '${subject.placeholder}.$member',
            type: valueType,
            idPrefix: recipe.id,
            name: subject.name,
            group: recipe.label,
          );
        }
      }
      for (final RecipeCustomAction custom in actions.custom) {
        yield StateAction(
          id: '${recipe.id}:${subject.name}:${custom.id}',
          label: TemplateRenderer.display(fill(custom.label, subject, handles)),
          group: recipe.label,
          template: fill(custom.expr, subject, handles),
        );
      }
    }
  }

  /// The recipe's subjects at this position, without duplicates or
  /// excluded types.
  List<RecipeSubject> subjects(BindingEnvironment environment) {
    final Map<String, RecipeSubject> result = <String, RecipeSubject>{};
    bool excluded(DartType type) => recipe.exclude.any((ClassRef ref) => FlutterTypes.isSubtypeOf(type, ref));
    void add(RecipeSubject s) {
      if (!excluded(s.type)) result.putIfAbsent('${s.kind}:${s.placeholder}', () => s);
    }

    for (final SubjectSelector selector in recipe.subjects) {
      switch (selector) {
        case ProvidedSubjects():
          for (final String key in selector.keys) {
            for (final InterfaceType type in environment.provided[key] ?? const <InterfaceType>[]) {
              add(RecipeSubject.type(type));
            }
          }
        case ClassSubjects():
          for (final InterfaceElement cls in environment.symbols.classes) {
            if (cls is ClassElement && !cls.isAbstract && FlutterTypes.isSubtypeOf(cls.thisType, selector.type)) {
              add(RecipeSubject.type(cls.thisType));
            }
          }
        case VariableSubjects():
          for (final TopLevelVariableElement variable in environment.symbols.variables) {
            if (variable.name != null && FlutterTypes.isSubtypeOf(variable.type, selector.type)) add(RecipeSubject.variable(variable));
          }
        case ScopeSubjects():
          for (final ScopeValue value in environment.scope.values) {
            if (FlutterTypes.isSubtypeOf(value.type, selector.type)) add(RecipeSubject.scope(value));
          }
      }
    }
    return result.values.toList();
  }

  /// `{context}` / `{ref}` for the recipe, or null when a required handle
  /// is not visible here.
  Map<String, String>? _handles(BindingScope scope) {
    final Map<String, String> handles = <String, String>{};
    if (recipe.requiresContext) {
      final String? context = scope.buildContext;
      if (context == null) return null;
      handles['context'] = context;
    }
    final ClassRef? ref = recipe.requiresRef;
    if (ref != null) {
      final String? value = scope.handle(ref);
      if (value == null) return null;
      handles['ref'] = value;
    }
    return handles;
  }

  ReactiveWrap? _wrap(BindingScope scope, RecipeSubject subject, Map<String, String> handles, String variable) {
    final String? template = recipe.wrap;
    if (template == null) return null;
    final String widget = RegExp(r'@\{([A-Za-z_$][\w$]*)').firstMatch(template)?.group(1) ?? 'Builder';
    final bool listensToSubject = template.contains('{x}') || template.contains('{subject}') || template.contains('{V}');
    for (final AstNode ancestor in scope.ancestors) {
      if (ancestor is! InstanceCreationExpression || ancestor.constructorName.type.name.lexeme != widget) continue;
      if (!listensToSubject) return null; // already inside a rebuilding wrapper (Obx, Observer…)
      final bool same = ancestor.argumentList.arguments.any(
        (Argument a) => (a is NamedArgument ? a.argumentExpression : a as Expression).toSource() == TemplateRenderer.display(subject.placeholder),
      );
      if (same) return null;
    }
    return ReactiveWrap(template: fill(template, subject, handles, value: variable), subject: subject.name, widget: widget);
  }

  static final RegExp _placeholders = RegExp(r'(?<![@\w])\{(context|ref|T|V|x|subject|name|value|call|event)\}');

  /// Substitutes recipe placeholders (not `@{…}`, `@use{…}`, `@arg{…}`).
  String fill(String template, RecipeSubject subject, Map<String, String> handles, {String? value, String? call, String? event}) =>
      template.replaceAllMapped(_placeholders, (Match m) {
        return switch (m.group(1)!) {
          'context' || 'ref' => handles[m.group(1)!] ?? m.group(0)!,
          'T' || 'V' || 'x' || 'subject' => subject.placeholder,
          'name' => subject.name,
          'value' => value ?? 'value',
          'call' => call ?? '',
          'event' => event ?? '',
          _ => m.group(0)!,
        };
      });
}
