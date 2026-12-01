import 'dart:io';

import 'package:path/path.dart' as p;

import '../binding/recipes/recipe_catalog.dart';
import '../components/component_host_generator.dart';
import '../binding/recipes/state_recipe.dart';
import '../engine.dart';
import '../project/package_profiles.dart';
import '../engine_exception.dart';
import 'agent_workspace.dart';
import 'mcp_server.dart';

/// The Flutter Designer tools for AI agents (MCP). Agents produce UI with
/// the same validated, semantic operations the visual designer uses; the
/// user refines visually. Nothing here bypasses validation.
List<McpTool<AgentWorkspace>> designerTools() => <McpTool<AgentWorkspace>>[
  const ProjectTool(),
  const SelectionTool(),
  const OutlineTool(),
  const DescribeWidgetTool(),
  const PaletteTool(),
  const ComponentsTool(),
  const ComponentHostTool(),
  const BindingsTool(),
  const EventActionsTool(),
  const EditTool(),
  const SelectWidgetTool(),
  const ScreenshotTool(),
  const HotReloadTool(),
  const AttachTool(),
];

/// Guidance sent in the MCP `initialize` result.
const String designerInstructions = '''
Flutter Designer: semantic, analyzer-validated editing of Flutter UI code, shown live in the running app.

Workflow:
1. `project` for context (dependencies, state management, live session).
2. `selection` tells which widget the user is pointing at in the running app (their focus).
3. `outline` (widget tree of a file) and `describe_widget` (typed properties, events, child slots) find targets.
   A target is {line, column} (1-based) of the widget's constructor name.
4. `edit` applies an operation (setProperty, insertWidget, wrapWidget, bindProperty, setEventAction…).
   Prefer it over raw text edits for UI changes: imports, const and formatting are handled; an edit that
   would add analysis errors is refused and nothing is written; the running app hot-reloads.
   Use `dryRun: true` to preview the change.
5. `screenshot` to check the result; `select_widget` to show the user which widget you mean.
6. `components` lists the project's own widget classes (file, kind, inheritance, required parameters,
   whether they can run alone); `component_host` prepares one to run in isolation (Component Session) and
   says which design-time values or dependencies it still needs.

The user keeps full control in VS Code (properties panel, undo, the code itself). Files with unsaved editor
changes are never overwritten. Output is plain Dart that follows Flutter's own idioms.''';

Map<String, Object?> _object(Map<String, Object?> properties, {List<String> required = const <String>[]}) => <String, Object?>{
  'type': 'object',
  'properties': properties,
  'required': ?(required.isEmpty ? null : required),
  'additionalProperties': false,
};

const Map<String, Object?> _file = <String, Object?>{
  'type': 'string',
  'description': 'Dart file, relative to the project root (e.g. lib/screens/home.dart) or absolute.',
};
const Map<String, Object?> _line = <String, Object?>{'type': 'integer', 'minimum': 1, 'description': '1-based line of the widget constructor name.'};
const Map<String, Object?> _column = <String, Object?>{'type': 'integer', 'minimum': 1, 'description': '1-based column of the widget constructor name.'};

extension on Map<String, Object?> {
  String string(String key) {
    final Object? value = this[key];
    if (value is! String || value.isEmpty) throw EngineException('invalidParams', 'Missing "$key".');
    return value;
  }

  int integer(String key) {
    final Object? value = this[key];
    if (value is int) return value;
    if (value is num) return value.toInt();
    throw EngineException('invalidParams', 'Missing integer "$key".');
  }

  Map<String, Object?> target() => <String, Object?>{'line': integer('line'), 'column': integer('column')};
}

/// Drops offsets (meaningless to agents) and keeps the tree compact.
Map<String, Object?> _compactNode(Map<String, Object?> node) => <String, Object?>{
  for (final MapEntry<String, Object?> e in node.entries)
    if (e.key != 'offset' && e.key != 'end')
      e.key: e.value is List
          ? <Object?>[for (final Object? c in e.value! as List<Object?>) c is Map ? _compactNode(c.cast<String, Object?>()) : c]
          : e.value is Map
              ? _compactNode((e.value! as Map).cast<String, Object?>())
              : e.value,
};

class ProjectTool extends McpTool<AgentWorkspace> {
  const ProjectTool();

  @override
  String get name => 'project';
  @override
  String get title => 'Project overview';
  @override
  String get description =>
      'Start here. The Flutter project: name, dependencies and what the designer learned from each one by itself '
      '(widgets, how state is registered/read, what rebuilds), edit operations, Flutter version, and whether an app is '
      'running in a design session (with what the user selected).';
  @override
  Map<String, Object?> get inputSchema => _object(const <String, Object?>{});

  @override
  Future<McpToolResult> call(Map<String, Object?> arguments, AgentWorkspace context) async {
    final DesignerCodeEngine engine = context.engine;
    final Map<String, Object?> info = engine.projectInfo();
    final SessionSnapshot? snapshot = context.snapshot;
    return McpToolResult.json(<String, Object?>{
      'name': info['name'],
      'root': context.projectRoot,
      'flutterVersion': _flutterVersion(context.sdkPath),
      'dependencies': info['dependencies'],
      'packages': <Map<String, Object?>>[
        for (final Map<String, Object?> profile in await engine.packageProfiles())
          <String, Object?>{'name': profile['name'], 'direct': profile['direct'], 'learned': PackageProfiles.summary(profile)},
      ],
      'recipes': <String>[for (final StateRecipe r in RecipeCatalog.load(engine.project).recipes) r.id],
      'operations': engine.info()['operations'],
      'liveSession': snapshot == null
          ? null
          : <String, Object?>{'runtime': snapshot.runtime, 'mode': snapshot.mode, 'selection': _relativeSelection(snapshot, context)},
    });
  }

  static String? _flutterVersion(String? dartSdk) {
    if (dartSdk == null) return null;
    final File file = File(p.join(p.dirname(p.dirname(dartSdk)), 'cache', 'flutter.version.json'));
    final File alt = File(p.join(p.dirname(dartSdk), 'flutter.version.json'));
    final File found = file.existsSync() ? file : alt;
    if (!found.existsSync()) return null;
    return RegExp(r'"frameworkVersion"\s*:\s*"([^"]+)"').firstMatch(found.readAsStringSync())?.group(1);
  }
}

Map<String, Object?>? _relativeSelection(SessionSnapshot snapshot, AgentWorkspace context) {
  final Map<String, Object?>? selection = snapshot.selection;
  if (selection == null) return null;
  final Object? file = selection['file'];
  return <String, Object?>{...selection, if (file is String) 'file': context.relative(file)};
}

class SelectionTool extends McpTool<AgentWorkspace> {
  const SelectionTool();

  @override
  String get name => 'selection';
  @override
  String get title => 'User selection';
  @override
  String get description =>
      'The widget the user selected in the running app or the designer (their current focus), with its typed '
      'description. Use it to resolve "this", "here", "the selected button".';
  @override
  Map<String, Object?> get inputSchema => _object(const <String, Object?>{});

  @override
  Future<McpToolResult> call(Map<String, Object?> arguments, AgentWorkspace context) async {
    final SessionSnapshot? snapshot = context.snapshot;
    if (snapshot == null) {
      return McpToolResult.error('No design session is running. Ask the user to start one in VS Code ("Flutter Designer: Start Design Session").');
    }
    final Map<String, Object?>? selection = snapshot.selection;
    final Object? file = selection?['file'];
    if (selection == null || file is! String) {
      return McpToolResult.json(<String, Object?>{'selection': null, 'mode': snapshot.mode}, summary: 'Nothing is selected.');
    }
    final Map<String, Object?> description = await context.engine.describeWidget(
      file,
      target: <String, Object?>{'line': selection['line'], 'column': selection['column']},
    );
    return McpToolResult.json(<String, Object?>{
      'selection': _relativeSelection(snapshot, context),
      'mode': snapshot.mode,
      'widget': DescribeWidgetTool.compact(description, detail: 'set'),
    });
  }
}

class OutlineTool extends McpTool<AgentWorkspace> {
  const OutlineTool();

  @override
  String get name => 'outline';
  @override
  String get title => 'Widget tree of a file';
  @override
  String get description =>
      'Source widget tree of a Dart file, grouped by declaration (build methods, helpers), with {line, column} '
      'targets for every widget. Loop/builder templates appear once (kind: generated).';
  @override
  Map<String, Object?> get inputSchema => _object(<String, Object?>{'file': _file}, required: <String>['file']);

  @override
  Future<McpToolResult> call(Map<String, Object?> arguments, AgentWorkspace context) async {
    final String path = context.resolve(arguments.string('file'));
    final Map<String, Object?> outline = await context.engine.outline(path);
    return McpToolResult.json(<String, Object?>{
      'file': context.relative(path),
      'roots': <Object?>[for (final Object? r in outline['roots']! as List<Object?>) _compactNode((r! as Map).cast<String, Object?>())],
    });
  }
}

class DescribeWidgetTool extends McpTool<AgentWorkspace> {
  const DescribeWidgetTool();

  @override
  String get name => 'describe_widget';
  @override
  String get title => 'Describe a widget';
  @override
  String get description =>
      'Typed description of the widget at {line, column}: properties (type, current value, editor kind, defaults, '
      'docs), events (null / closure / method), child slots and parent. detail "set" (default) lists only the '
      'arguments written in code in full and the others by name and type; "all" returns everything.';
  @override
  Map<String, Object?> get inputSchema => _object(<String, Object?>{
    'file': _file,
    'line': _line,
    'column': _column,
    'detail': <String, Object?>{'type': 'string', 'enum': <String>['set', 'all'], 'default': 'set'},
  }, required: <String>['file', 'line', 'column']);

  @override
  Future<McpToolResult> call(Map<String, Object?> arguments, AgentWorkspace context) async {
    final String path = context.resolve(arguments.string('file'));
    final Map<String, Object?> description = await context.engine.describeWidget(path, target: arguments.target());
    return McpToolResult.json(compact(description, detail: arguments['detail'] == 'all' ? 'all' : 'set'));
  }

  static Map<String, Object?> compact(Map<String, Object?> description, {required String detail}) {
    final Map<String, Object?> result = _compactNode(description)..remove('path')..remove('categories');
    if (detail == 'all') return result;
    final List<Map<String, Object?>> properties = <Map<String, Object?>>[
      for (final Object? p in description['properties']! as List<Object?>) (p! as Map).cast<String, Object?>(),
    ];
    result['properties'] = <Object?>[
      for (final Map<String, Object?> p in properties)
        if (p['hasArgument'] == true) _compactNode(p)..remove('documentation'),
    ];
    result['otherProperties'] = <String>[
      for (final Map<String, Object?> p in properties)
        if (p['hasArgument'] != true) '${p['name']}: ${p['type']}',
    ];
    return result;
  }
}

class PaletteTool extends McpTool<AgentWorkspace> {
  const PaletteTool();

  @override
  String get name => 'palette';
  @override
  String get title => 'Available widgets';
  @override
  String get description =>
      'Widgets that can be inserted: Flutter SDK catalog, the project\'s own widgets and package widgets. Each has '
      'an id for edit/insertWidget ({widget: {definitionId}}), its required inputs and whether it can wrap. '
      'Filter with query (matches name or category).';
  @override
  Map<String, Object?> get inputSchema => _object(<String, Object?>{
    'query': <String, Object?>{'type': 'string'},
    'group': <String, Object?>{'type': 'string', 'description': 'e.g. Project, Layout, Material, or a package name.'},
  });

  @override
  Future<McpToolResult> call(Map<String, Object?> arguments, AgentWorkspace context) async {
    final Map<String, Object?> palette = await context.engine.palette();
    final String query = ((arguments['query'] as String?) ?? '').toLowerCase();
    final String? group = arguments['group'] as String?;
    final List<Map<String, Object?>> widgets = <Map<String, Object?>>[
      for (final Object? w in palette['widgets']! as List<Object?>)
        if (_matches((w! as Map).cast<String, Object?>(), query, group))
          <String, Object?>{
            'id': (w as Map)['id'],
            'name': w['displayName'],
            'group': w['group'],
            'category': w['category'],
            'canWrap': w['canWrap'],
            if ((w['requiredInputs'] as List<Object?>?)?.isNotEmpty ?? false) 'requiredInputs': w['requiredInputs'],
          },
    ];
    return McpToolResult.json(<String, Object?>{
      'count': widgets.length,
      'widgets': widgets.take(150).toList(),
      if (widgets.length > 150) 'truncated': true,
    });
  }

  static bool _matches(Map<String, Object?> w, String query, String? group) {
    if (group != null && w['group'] != group && w['category'] != group && w['package'] != group) return false;
    if (query.isEmpty) return true;
    return '${w['displayName']} ${w['category']} ${w['id']}'.toLowerCase().contains(query);
  }
}

class ComponentsTool extends McpTool<AgentWorkspace> {
  const ComponentsTool();

  @override
  String get name => 'components';
  @override
  String get title => 'Project components';
  @override
  String get description =>
      "The project's widget classes (and local packages'): file and line, kind (component, screen, layout…), "
      'superclasses, constructor parameters, whether it can run alone with generated design-time values '
      '(previewable; otherwise `missing` lists the parameters that need values) and its scenarios. '
      'Filter with query (name, package, file, kind) or file.';
  @override
  Map<String, Object?> get inputSchema => _object(<String, Object?>{
    'query': <String, Object?>{'type': 'string'},
    'file': _file,
  });

  @override
  Future<McpToolResult> call(Map<String, Object?> arguments, AgentWorkspace context) async {
    final List<Map<String, Object?>> components = await context.engine.components(
      query: arguments['query'] as String?,
      file: arguments['file'] as String?,
    );
    return McpToolResult.json(<String, Object?>{
      'count': components.length,
      'components': <Object?>[
        for (final Map<String, Object?> c in components.take(150))
          <String, Object?>{
            for (final MapEntry<String, Object?> e in c.entries)
              if (e.key != 'id') e.key: e.value is String && e.key == 'file' ? p.relative(e.value! as String, from: context.engine.project.root).replaceAll(r'\', '/') : e.value,
          },
      ],
      if (components.length > 150) 'truncated': true,
    });
  }
}

class ComponentHostTool extends McpTool<AgentWorkspace> {
  const ComponentHostTool();

  @override
  String get name => 'component_host';
  @override
  String get title => 'Prepare a component to run alone';
  @override
  String get description =>
      'Generates the Component Session entrypoint (.dart_tool/flutter_designer/component_main.dart) that runs ONE '
      'widget class in isolation inside a Material/Cupertino/minimal host, with design-time values for its '
      'required parameters. Returns ok, the values used, `missing` parameters (pass them in `arguments` as Dart '
      'expressions), `requirements` (dependencies the widget reads from the tree, e.g. context.watch<T>()) and the '
      "scenarios. The user runs it from VS Code (▶ Preview / ✎ Design above the class). Never writes lib/.";
  @override
  Map<String, Object?> get inputSchema => _object(<String, Object?>{
    'file': _file,
    'name': <String, Object?>{'type': 'string', 'description': 'Widget class (or @Preview function) name.'},
    'environment': <String, Object?>{
      'type': 'string',
      'enum': <String>['auto', 'material', 'cupertino', 'minimal', 'app'],
      'description': "app = inside the app's own context (its main() runs; the component is pushed over its navigator).",
    },
    'scenario': <String, Object?>{'type': 'string'},
    'arguments': <String, Object?>{
      'type': 'object',
      'additionalProperties': <String, Object?>{'type': 'string'},
      'description': 'Design-time values: parameter name -> Dart expression.',
    },
  }, required: <String>['file', 'name']);

  @override
  Future<McpToolResult> call(Map<String, Object?> arguments, AgentWorkspace context) async {
    final Map<String, Object?> result = await context.engine.generateComponentHost(ComponentHostRequest(
      file: arguments.string('file'),
      name: arguments.string('name'),
      environment: (arguments['environment'] as String?) ?? 'auto',
      scenario: arguments['scenario'] as String?,
      arguments: <String, String>{
        if (arguments['arguments'] is Map)
          for (final MapEntry<Object?, Object?> e in (arguments['arguments']! as Map).entries) '${e.key}': '${e.value}',
      },
    ));
    result.remove('content');
    return McpToolResult.json(result);
  }
}

class BindingsTool extends McpTool<AgentWorkspace> {
  const BindingsTool();

  @override
  String get name => 'bindings';
  @override
  String get title => 'Values a property can bind to';
  @override
  String get description =>
      'Values in scope at a widget that fit a property (locals, State fields, widget fields, provider / bloc / '
      'Riverpod state, ValueNotifiers), already adapted to the type (\'\$count\', name ?? \'\', x.toDouble()). '
      'Apply one with edit/bindProperty {target, name, path?, candidate: id}.';
  @override
  Map<String, Object?> get inputSchema => _object(<String, Object?>{
    'file': _file,
    'line': _line,
    'column': _column,
    'property': <String, Object?>{'type': 'string', 'description': 'Parameter name, e.g. data, color, width.'},
    'path': <String, Object?>{
      'type': 'array',
      'items': <String, Object?>{'type': 'string'},
      'description': 'Composite path, e.g. ["style"] for Text.style.fontSize.',
    },
  }, required: <String>['file', 'line', 'column', 'property']);

  @override
  Future<McpToolResult> call(Map<String, Object?> arguments, AgentWorkspace context) async {
    final String path = context.resolve(arguments.string('file'));
    return McpToolResult.json(await context.engine.bindings(
      path,
      target: arguments.target(),
      name: arguments.string('property'),
      path: <String>[for (final Object? s in (arguments['path'] as List<Object?>?) ?? const <Object?>[]) '$s'],
    ));
  }
}

class EventActionsTool extends McpTool<AgentWorkspace> {
  const EventActionsTool();

  @override
  String get name => 'event_actions';
  @override
  String get title => 'State-management actions for events';
  @override
  String get description =>
      'Actions an event of the widget can trigger, generated as idiomatic code: setState changes, ValueNotifier, '
      'provider (context.read<T>().m()), bloc (add(Event())), Riverpod (ref.read(p.notifier).m()). Apply with '
      'edit/setEventAction {target, name: "onPressed", action: {kind: "state", id, arguments}}. Navigation, '
      'SnackBar and dialogs are kinds of their own (see edit).';
  @override
  Map<String, Object?> get inputSchema => _object(<String, Object?>{'file': _file, 'line': _line, 'column': _column}, required: <String>['file', 'line', 'column']);

  @override
  Future<McpToolResult> call(Map<String, Object?> arguments, AgentWorkspace context) async {
    final String path = context.resolve(arguments.string('file'));
    return McpToolResult.json(await context.engine.eventActions(path, target: arguments.target()));
  }
}

class EditTool extends McpTool<AgentWorkspace> {
  const EditTool();

  @override
  String get name => 'edit';
  @override
  String get title => 'Apply a semantic UI edit';
  @override
  bool get readOnly => false;
  @override
  String get description => '''
Applies one semantic edit to a Dart file, validated by the analyzer (refused if it would add errors; nothing is
written then), with imports, const and formatting handled, then hot-reloads the running app.
Targets are {line, column} of a widget constructor name (from outline / describe_widget / selection).
Values: {kind: "literal", value} | {kind: "expression", source} | {kind: "null"} | typed ones from describe_widget
(color {argb}, edgeInsets {left,top,right,bottom}, enum/preset {value, className}, duration {milliseconds}…).
Operations and params:
- setProperty: target, name, value, path? (composite, e.g. ["style"]), overwriteExpression?
- setProperties: target, values: [{name, path?, value}]
- removeProperty: target, name, path?
- bindProperty: target, name, path?, candidate (id from bindings)
- setEventAction: target, name (event), action: {kind: navigate (widget: palette id) | navigateNamed (route) | goRoute (route) | snackbar (message) | dialog (title, message) | pop | state (id, arguments from event_actions)}
- createEventHandler: target, name (event), methodName?
- insertWidget: parent (target), slot?, index? | before? | after? (targets), widget: {definitionId} (palette id) | {source: "Dart"}, arguments?
- deleteWidget: target
- moveWidget: target, parent, slot?, index? | before? | after?
- moveSibling: target, direction: up | down
- duplicateWidget: target
- wrapWidget: target, wrapper (palette id) | template ("@{Padding}(padding: const EdgeInsets.all(8), child: \$child)")
- unwrapWidget: target
- convertWidget: target, to (from describe_widget node.conversions)
A "needsDecision" result lists options: repeat with params.strategy set to one of them.''';
  @override
  Map<String, Object?> get inputSchema => _object(<String, Object?>{
    'file': _file,
    'operation': <String, Object?>{'type': 'string', 'description': 'Operation name (see the description).'},
    'params': <String, Object?>{'type': 'object', 'description': 'Operation parameters (see the description).'},
    'dryRun': <String, Object?>{'type': 'boolean', 'default': false, 'description': 'Return the change without writing it.'},
    'reload': <String, Object?>{'type': 'boolean', 'default': true, 'description': 'Hot-reload the running app after writing.'},
  }, required: <String>['file', 'operation', 'params']);

  @override
  Future<McpToolResult> call(Map<String, Object?> arguments, AgentWorkspace context) async {
    final String path = context.resolve(arguments.string('file'));
    if (context.snapshot?.isDirty(path) ?? false) {
      return McpToolResult.error(
        '${context.relative(path)} has unsaved changes in the editor. Ask the user to save it first; the edit was not applied.',
      );
    }
    final String before = File(path).readAsStringSync();
    final Map<String, Object?> result = await context.engine.edit(
      path,
      content: before,
      operation: arguments.string('operation'),
      params: ((arguments['params'] as Map?) ?? const <String, Object?>{}).cast<String, Object?>(),
    );
    final Object? status = result['status'];
    if (status == 'needsDecision') {
      return McpToolResult.json(<String, Object?>{
        'status': status,
        'message': result['message'],
        'options': result['options'],
        'hint': 'Repeat the edit with params.strategy set to one of the option ids.',
      });
    }
    if (status != 'ok') {
      return McpToolResult.error(
        'Edit not applied (${result['code'] ?? status}): ${result['message']}',
        data: <String, Object?>{for (final MapEntry<String, Object?> e in result.entries) if (e.key != 'path') e.key: e.value},
      );
    }
    final String after = result['newContent']! as String;
    final Map<String, Object?>? anchor = (result['anchor'] as Map?)?.cast<String, Object?>();
    final Map<String, Object?> response = <String, Object?>{
      'status': arguments['dryRun'] == true ? 'preview' : 'applied',
      'label': result['label'],
      'file': context.relative(path),
      'diff': LineDiff.describe(before, after),
      if (anchor != null) 'widget': <String, Object?>{'line': anchor['line'], 'column': anchor['column']},
      'constRepaired': result['constRepaired'],
    };
    if (arguments['dryRun'] == true || after == before) return McpToolResult.json(response);
    File(path).writeAsStringSync(after);
    await context.engine.filesChanged(<String>[path]);
    if (arguments['reload'] != false) {
      final LiveSession? live = await context.live();
      if (live != null) {
        try {
          await live.reload();
          response['reloaded'] = true;
        } on Object catch (e) {
          response['reloaded'] = false;
          response['reloadError'] = '$e';
        }
      } else {
        response['reloaded'] = false;
      }
    }
    return McpToolResult.json(response);
  }
}

class SelectWidgetTool extends McpTool<AgentWorkspace> {
  const SelectWidgetTool();

  @override
  String get name => 'select_widget';
  @override
  String get title => 'Select a widget in the running app';
  @override
  bool get readOnly => false;
  @override
  String get description =>
      'Selects the widget at {line, column} in the running app and in VS Code\'s designer panels, so the user sees '
      'what you are talking about (changes no code). Needs the full design session.';
  @override
  Map<String, Object?> get inputSchema => _object(<String, Object?>{'file': _file, 'line': _line, 'column': _column}, required: <String>['file', 'line', 'column']);

  @override
  Future<McpToolResult> call(Map<String, Object?> arguments, AgentWorkspace context) async {
    final String path = context.resolve(arguments.string('file'));
    final LiveSession live = await context.requireLive();
    final Map<String, Object?> result = await live.designer('select', <String, String>{
      'file': path,
      'line': '${arguments.integer('line')}',
      'column': '${arguments.integer('column')}',
    });
    final Object? node = result['node'];
    if (node == null) return McpToolResult.error('That widget is not on screen right now (not built, or in another route).');
    final Map<String, Object?> n = (node as Map).cast<String, Object?>();
    return McpToolResult.json(<String, Object?>{'selected': n['type'], 'size': n['size']});
  }
}

class ScreenshotTool extends McpTool<AgentWorkspace> {
  const ScreenshotTool();

  @override
  String get name => 'screenshot';
  @override
  String get title => 'Screenshot of the running app';
  @override
  String get description =>
      'PNG rendered by the running app: of the widget at {file, line, column} if given, otherwise of the whole '
      'screen. Use it to check an edit. Needs the full design session.';
  @override
  Map<String, Object?> get inputSchema => _object(<String, Object?>{
    'file': _file,
    'line': _line,
    'column': _column,
    'maxSize': <String, Object?>{'type': 'integer', 'default': 800, 'description': 'Longest side in pixels.'},
  });

  @override
  Future<McpToolResult> call(Map<String, Object?> arguments, AgentWorkspace context) async {
    final LiveSession live = await context.requireLive();
    final Map<String, String> target;
    if (arguments['file'] is String) {
      target = <String, String>{
        'file': context.resolve(arguments.string('file')),
        'line': '${arguments.integer('line')}',
        'column': '${arguments.integer('column')}',
      };
    } else {
      final Map<String, Object?> tree = await live.designer('getTree');
      final List<Object?> roots = (tree['roots'] as List<Object?>?) ?? const <Object?>[];
      if (roots.isEmpty) return McpToolResult.error('The app shows no project widget yet.');
      target = <String, String>{'id': '${(roots.first! as Map)['id']}'};
    }
    final Map<String, Object?> shot = await live.designer('screenshot', <String, String>{
      ...target,
      'maxSize': '${(arguments['maxSize'] as num?)?.toInt() ?? 800}',
    });
    final Object? png = shot['png'];
    if (png is! String) return McpToolResult.error('Nothing to capture (the widget has no size or is off screen).');
    return McpToolResult.image(png, caption: 'Rendered by the app: ${shot['width']}×${shot['height']} px.');
  }
}

class HotReloadTool extends McpTool<AgentWorkspace> {
  const HotReloadTool();

  @override
  String get name => 'hot_reload';
  @override
  String get title => 'Hot reload the running app';
  @override
  bool get readOnly => false;
  @override
  String get description => 'Hot-reloads the running app (after editing files by other means than edit, which reloads by itself).';
  @override
  Map<String, Object?> get inputSchema => _object(const <String, Object?>{});

  @override
  Future<McpToolResult> call(Map<String, Object?> arguments, AgentWorkspace context) async {
    await (await context.requireLive()).reload();
    return McpToolResult.json(const <String, Object?>{'reloaded': true});
  }
}

class AttachTool extends McpTool<AgentWorkspace> {
  const AttachTool();

  @override
  String get name => 'attach';
  @override
  String get title => 'Attach to a running app';
  @override
  bool get readOnly => false;
  @override
  String get description =>
      'Uses the app at this VM service URI (ws://…) for selection, screenshots and reloads, when you started '
      '`flutter run` yourself. Not needed when the user runs a design session in VS Code.';
  @override
  Map<String, Object?> get inputSchema =>
      _object(<String, Object?>{'vmServiceUri': <String, Object?>{'type': 'string'}}, required: <String>['vmServiceUri']);

  @override
  Future<McpToolResult> call(Map<String, Object?> arguments, AgentWorkspace context) async {
    await context.attach(arguments.string('vmServiceUri'));
    final LiveSession live = await context.requireLive();
    return McpToolResult.json(<String, Object?>{'attached': true, 'designerRuntime': live.hasDesignerRuntime});
  }
}

/// A compact single-hunk line diff for reporting an edit to a model.
abstract final class LineDiff {
  static String describe(String before, String after, {int context = 1}) {
    final List<String> a = before.split('\n');
    final List<String> b = after.split('\n');
    int start = 0;
    while (start < a.length && start < b.length && a[start] == b[start]) {
      start++;
    }
    int endA = a.length - 1;
    int endB = b.length - 1;
    while (endA >= start && endB >= start && a[endA] == b[endB]) {
      endA--;
      endB--;
    }
    if (start > endA && start > endB) return '(no change)';
    final int from = (start - context).clamp(0, a.length);
    final StringBuffer out = StringBuffer('@@ -${from + 1} +${from + 1} @@\n');
    for (int i = from; i < start; i++) {
      out.writeln('  ${a[i]}');
    }
    for (int i = start; i <= endA; i++) {
      out.writeln('- ${a[i]}');
    }
    for (int i = start; i <= endB; i++) {
      out.writeln('+ ${b[i]}');
    }
    for (int i = endA + 1; i < a.length && i <= endA + context; i++) {
      out.writeln('  ${a[i]}');
    }
    return out.toString().trimRight();
  }
}
