import '../binding/binding_model.dart';
import '../engine_exception.dart';
import '../model/widget_node.dart';
import '../registry/template_builder.dart';
import '../registry/widget_definition.dart';
import '../values/codecs.dart' show dartString;
import '../values/value_codec.dart';
import 'edit_operation.dart';

/// Renders a prepared action's callback body inside the change builder (so
/// names are qualified and imports added for the edited file).
typedef ActionRenderer = String Function(NameQualifier names);

/// Generates the callback body of one kind of event action (§31 "Select
/// Action") as idiomatic Flutter. One class per kind; new kinds are
/// registered without touching the operation or the other builders.
abstract class EventActionBuilder {
  const EventActionBuilder();

  /// `action.kind` handled by this builder.
  String get kind;

  /// Validates [action] and resolves what it needs (async lookups happen
  /// here, outside the change builder).
  Future<ActionRenderer> prepare(Map<String, Object?> action, EditContext context, WidgetNode node);
}

/// The default action kinds.
const List<EventActionBuilder> defaultEventActions = <EventActionBuilder>[
  NavigateAction(),
  NavigateNamedAction(),
  GoRouteAction(),
  SnackBarAction(),
  DialogAction(),
  PopAction(),
  StateManagementAction(),
];

String _w(NameQualifier names, String name) => names.qualify(name, importId: 'flutter:widgets');
String _m(NameQualifier names, String name) => names.qualify(name, importId: 'flutter:material');
String _text(NameQualifier names, Object? value, String fallback) =>
    '${_w(names, 'Text')}(${dartString(value is String && value.isNotEmpty ? value : fallback)})';

/// `Navigator.of(context).push(MaterialPageRoute(builder: (context) => Screen()))`.
class NavigateAction extends EventActionBuilder {
  const NavigateAction();

  @override
  String get kind => 'navigate';

  @override
  Future<ActionRenderer> prepare(Map<String, Object?> action, EditContext context, WidgetNode node) async {
    final String? id = action.optionalString('widget');
    final WidgetDefinition? destination = id == null ? null : await context.registry.require(id);
    if (destination == null || destination.template == null || destination.requiredInputs.isNotEmpty) {
      throw EngineException('invalidAction', 'Navigate needs a destination widget that can be created without inputs.');
    }
    return (NameQualifier names) {
      final String screen = TemplateRenderer.render(destination.template!, names, defaultImportId: destination.importId);
      final String created = destination.constCapable ? 'const $screen' : screen;
      return '${_w(names, 'Navigator')}.of(context).push(${_m(names, 'MaterialPageRoute')}<void>(builder: (context) => $created))';
    };
  }
}

/// `Navigator.of(context).pushNamed('/route')`.
class NavigateNamedAction extends EventActionBuilder {
  const NavigateNamedAction();

  @override
  String get kind => 'navigateNamed';

  @override
  Future<ActionRenderer> prepare(Map<String, Object?> action, EditContext context, WidgetNode node) async {
    final String? route = action.optionalString('route');
    if (route == null) throw EngineException('invalidAction', 'navigateNamed needs a route');
    return (NameQualifier names) => '${_w(names, 'Navigator')}.of(context).pushNamed(${dartString(route)})';
  }
}

/// go_router: `context.go('/route')` / `context.push('/route')`.
class GoRouteAction extends EventActionBuilder {
  const GoRouteAction();

  @override
  String get kind => 'goRoute';

  @override
  Future<ActionRenderer> prepare(Map<String, Object?> action, EditContext context, WidgetNode node) async {
    final String? route = action.optionalString('route');
    if (route == null) throw EngineException('invalidAction', 'goRoute needs a route');
    final String method = action['method'] == 'push' ? 'push' : 'go';
    return (NameQualifier names) {
      // The go/push extension methods on BuildContext come from go_router.
      names.require('GoRouterHelper', importId: 'package:go_router/go_router.dart');
      return 'context.$method(${dartString(route)})';
    };
  }
}

/// `ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(…)))`.
class SnackBarAction extends EventActionBuilder {
  const SnackBarAction();

  @override
  String get kind => 'snackbar';

  @override
  Future<ActionRenderer> prepare(Map<String, Object?> action, EditContext context, WidgetNode node) async {
    return (NameQualifier names) => '${_m(names, 'ScaffoldMessenger')}.of(context).showSnackBar('
        'const ${_m(names, 'SnackBar')}(content: ${_text(names, action['message'], 'Done')}))';
  }
}

/// `showDialog(context: context, builder: (context) => AlertDialog(…))`.
class DialogAction extends EventActionBuilder {
  const DialogAction();

  @override
  String get kind => 'dialog';

  @override
  Future<ActionRenderer> prepare(Map<String, Object?> action, EditContext context, WidgetNode node) async {
    return (NameQualifier names) => '${_m(names, 'showDialog')}<void>(context: context, builder: (context) => ${_m(names, 'AlertDialog')}('
        'title: const ${_text(names, action['title'], 'Title')}, '
        'content: const ${_text(names, action['message'], 'Message')}, '
        'actions: [${_m(names, 'TextButton')}(onPressed: () => ${_w(names, 'Navigator')}.of(context).pop(), '
        'child: const ${_text(names, null, 'OK')})]))';
  }
}

/// `Navigator.of(context).pop()`.
class PopAction extends EventActionBuilder {
  const PopAction();

  @override
  String get kind => 'pop';

  @override
  Future<ActionRenderer> prepare(Map<String, Object?> action, EditContext context, WidgetNode node) async {
    return (NameQualifier names) => '${_w(names, 'Navigator')}.of(context).pop()';
  }
}

/// `{kind: 'state', id, arguments: {name: dartExpression}}`: an action
/// contributed by a state-management adapter at this widget (setState,
/// ValueNotifier, Provider, Bloc, Riverpod). The id is re-resolved here, so
/// only actions valid at this position are generated.
class StateManagementAction extends EventActionBuilder {
  const StateManagementAction();

  @override
  String get kind => 'state';

  @override
  Future<ActionRenderer> prepare(Map<String, Object?> action, EditContext context, WidgetNode node) async {
    final StateAction resolved = await context.bindings.action(node, context.unit, action.requireString('id'));
    final Map<String, Object?> given = action.optionalMap('arguments') ?? const <String, Object?>{};
    final Map<String, String> arguments = <String, String>{};
    for (final ActionArgument argument in resolved.arguments) {
      final Object? value = given[argument.name];
      if (value is! String || value.trim().isEmpty) {
        throw EngineException('missingArgument', '${resolved.label} needs a value for "${argument.name}" (${argument.type}).');
      }
      ExpressionValues.validate(value);
      arguments[argument.name] = value.trim();
    }
    return (NameQualifier names) =>
        TemplateRenderer.render(resolved.template, names, defaultImportId: 'flutter:widgets', arguments: arguments);
  }
}
