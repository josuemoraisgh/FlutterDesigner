import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../analysis/flutter_types.dart';
import '../edits/text_edit.dart';
import '../values/value_codec.dart';
import 'property_categories.dart';
import 'widget_node.dart';

/// Builds the JSON description of a widget node shown by the property editor:
/// properties (typed, with editors and current values), child slots, events
/// and structural context. Read-only: it never edits.
class WidgetDescriber {
  WidgetDescriber(this.codecs);

  final ValueCodecRegistry codecs;

  Map<String, Object?> describe(WidgetNode node, ResolvedUnitResult unit) {
    final LineColumn at = LineColumn.of(unit.content, node.creationOffset);
    final ParentLink link = node.parentLink;
    final InterfaceElement? classElement = node.classElement;
    final List<Map<String, Object?>> properties = <Map<String, Object?>>[];
    final List<Map<String, Object?>> slots = <Map<String, Object?>>[];
    final List<Map<String, Object?>> events = <Map<String, Object?>>[];

    for (final FormalParameterElement parameter in node.parameters) {
      final String? name = parameter.name;
      if (name == null) continue;
      final DartType type = parameter.type;
      final Expression? argument = node.argumentFor(parameter);
      if (FlutterTypes.isWidget(type) || FlutterTypes.isWidgetList(type) || FlutterTypes.isWidgetBuilder(type)) {
        slots.add(_slot(node, parameter, argument, unit));
      } else if (type is FunctionType) {
        events.add(_event(parameter, argument));
      } else {
        properties.add(_property(parameter, argument));
      }
    }

    final List<String> limitations = <String>[
      if (classElement == null) 'The constructor could not be resolved; fix analysis errors first.',
      if (link.kind == NodeKind.generated)
        'This widget is a template (loop/builder): property edits apply to every generated instance.',
    ];

    return <String, Object?>{
      'node': <String, Object?>{
        'className': node.className,
        'constructor': node.namedConstructor,
        'displayName': node.displayName,
        'library': classElement?.library.uri.toString(),
        'offset': node.offset,
        'end': node.end,
        'line': at.line,
        'column': at.column,
        'kind': link.kind.name,
        'isConst': node.isConst,
        'hasExplicitConst': node.hasExplicitConst,
        'documentation': Docs.summary(classElement?.documentationComment),
      },
      'parent': _parent(link, unit),
      'properties': properties,
      'slots': slots,
      'events': events,
      'categories': PropertyCategories.ordered,
      'limitations': limitations,
    };
  }

  Map<String, Object?>? _parent(ParentLink link, ResolvedUnitResult unit) {
    final InstanceCreationExpression? owner = link.owner;
    if (owner != null) {
      final LineColumn at = LineColumn.of(unit.content, owner.constructorName.offset);
      return <String, Object?>{
        'className': owner.constructorName.type.name.lexeme,
        'slot': link.slot,
        'line': at.line,
        'column': at.column,
        if (link.list != null && link.listEntry != null) 'index': link.list!.elements.indexOf(link.listEntry!),
      };
    }
    final Declaration? declaration = link.declaration;
    if (declaration != null) {
      return <String, Object?>{'declaration': _declarationName(declaration)};
    }
    return null;
  }

  static String? _declarationName(Declaration declaration) => switch (declaration) {
    MethodDeclaration() => declaration.name.lexeme,
    FunctionDeclaration() => declaration.name.lexeme,
    VariableDeclaration() => declaration.name.lexeme,
    _ => null,
  };

  Map<String, Object?> _property(FormalParameterElement parameter, Expression? argument) {
    final DartType type = parameter.type;
    final ValueCodec? codec = codecs.codecFor(type);
    final String name = parameter.name!;
    return <String, Object?>{
      'name': name,
      'type': type.getDisplayString(),
      'editor': codec?.editor ?? 'expression',
      if (codec != null) 'hints': codec.hints(type),
      'named': parameter.isNamed,
      'required': parameter.isRequired,
      'nullable': FlutterTypes.isNullable(type),
      'defaultValue': Docs.defaultValue(parameter),
      'documentation': Docs.summary(Docs.parameterDoc(parameter)),
      'category': PropertyCategories.categorize(name, isEvent: false),
      'hasArgument': argument != null,
      if (argument != null) 'value': codecs.decode(argument, type),
    };
  }

  Map<String, Object?> _event(FormalParameterElement parameter, Expression? argument) {
    final String name = parameter.name!;
    return <String, Object?>{
      'name': name,
      'type': parameter.type.getDisplayString(),
      'required': parameter.isRequired,
      'nullable': FlutterTypes.isNullable(parameter.type),
      'documentation': Docs.summary(Docs.parameterDoc(parameter)),
      'category': PropertyCategories.events,
      'hasArgument': argument != null,
      if (argument != null) 'value': describeCallback(argument),
    };
  }

  /// Classifies a callback argument: null, closure, method reference, other.
  static Map<String, Object?> describeCallback(Expression argument) {
    final Expression e = argument.unParenthesized;
    final String source = argument.toSource();
    if (e is NullLiteral) return <String, Object?>{'kind': 'null', 'source': source};
    if (e is FunctionExpression) {
      final FunctionBody body = e.body;
      final bool empty = body is BlockFunctionBody && body.block.statements.isEmpty;
      return <String, Object?>{'kind': 'closure', 'source': source, 'empty': empty, 'offset': e.offset};
    }
    final Element? element = switch (e) {
      SimpleIdentifier() => e.element,
      PrefixedIdentifier() => e.element,
      PropertyAccess() => e.propertyName.element,
      _ => null,
    };
    if (element is ExecutableElement) {
      return <String, Object?>{'kind': 'methodRef', 'source': source, 'method': element.name};
    }
    return <String, Object?>{'kind': 'expression', 'source': source};
  }

  Map<String, Object?> _slot(WidgetNode node, FormalParameterElement parameter, Expression? argument, ResolvedUnitResult unit) {
    final DartType type = parameter.type;
    final String kind = FlutterTypes.isWidgetList(type)
        ? 'list'
        : FlutterTypes.isWidgetBuilder(type)
            ? 'builder'
            : 'single';
    return <String, Object?>{
      'name': parameter.name,
      'kind': kind,
      'type': type.getDisplayString(),
      'required': parameter.isRequired,
      'nullable': FlutterTypes.isNullable(type),
      'acceptsPreferredSize': FlutterTypes.isSubtypeOf(type, FlutterTypes.preferredSizeWidget),
      'documentation': Docs.summary(Docs.parameterDoc(parameter)),
      'occupied': argument != null && argument is! NullLiteral,
      if (argument != null) 'children': kind == 'list' ? _listChildren(argument, unit) : <Object?>[_entry(argument, unit)],
    };
  }

  List<Map<String, Object?>> _listChildren(Expression argument, ResolvedUnitResult unit) {
    final Expression list = argument.unParenthesized;
    if (list is! ListLiteral) return <Map<String, Object?>>[_entry(argument, unit)];
    return <Map<String, Object?>>[for (final CollectionElement element in list.elements) _collectionEntry(element, unit)];
  }

  Map<String, Object?> _collectionEntry(CollectionElement element, ResolvedUnitResult unit) {
    return switch (element) {
      IfElement() => <String, Object?>{
        'kind': 'if',
        'condition': element.expression.toSource(),
        'then': _collectionEntry(element.thenElement, unit),
        if (element.elseElement != null) 'else': _collectionEntry(element.elseElement!, unit),
        'offset': element.offset,
      },
      ForElement() => <String, Object?>{
        'kind': 'for',
        'header': element.forLoopParts.toSource(),
        'body': _collectionEntry(element.body, unit),
        'offset': element.offset,
      },
      SpreadElement() => <String, Object?>{
        'kind': 'spread',
        'nullAware': element.isNullAware,
        'source': element.expression.toSource(),
        'offset': element.offset,
      },
      Expression() => _entry(element, unit),
      _ => <String, Object?>{'kind': 'expression', 'source': element.toSource(), 'offset': element.offset},
    };
  }

  Map<String, Object?> _entry(Expression expression, ResolvedUnitResult unit) {
    final Expression e = expression.unParenthesized;
    if (e is InstanceCreationExpression && FlutterTypes.isWidget(e.staticType)) {
      final LineColumn at = LineColumn.of(unit.content, e.constructorName.offset);
      return <String, Object?>{
        'kind': 'widget',
        'className': e.constructorName.type.name.lexeme,
        'displayName': e.constructorName.toSource(),
        'line': at.line,
        'column': at.column,
        'offset': e.offset,
      };
    }
    if (e is FunctionExpression) {
      return <String, Object?>{'kind': 'builder', 'source': _abbreviate(e.toSource()), 'offset': e.offset};
    }
    return <String, Object?>{'kind': 'expression', 'source': _abbreviate(e.toSource()), 'offset': e.offset};
  }

  static String _abbreviate(String source) => source.length <= 80 ? source : '${source.substring(0, 79)}…';
}

/// Documentation helpers (dartdoc comments -> short plain text).
abstract final class Docs {
  static String? parameterDoc(FormalParameterElement parameter) {
    FormalParameterElement current = parameter;
    for (int depth = 0; depth < 8; depth++) {
      if (current is FieldFormalParameterElement) {
        final String? doc = current.field?.documentationComment;
        if (doc != null) return doc;
      }
      if (current is SuperFormalParameterElement) {
        final FormalParameterElement? next = current.superConstructorParameter;
        if (next == null) break;
        current = next;
        continue;
      }
      break;
    }
    return parameter.documentationComment;
  }

  static String? defaultValue(FormalParameterElement parameter) {
    FormalParameterElement current = parameter;
    for (int depth = 0; depth < 8; depth++) {
      if (current.defaultValueCode != null) return current.defaultValueCode;
      if (current is SuperFormalParameterElement && current.superConstructorParameter != null) {
        current = current.superConstructorParameter!;
        continue;
      }
      break;
    }
    return null;
  }

  /// First paragraph of a `///` comment, without markers.
  static String? summary(String? comment, {int max = 600}) {
    if (comment == null) return null;
    final List<String> lines = <String>[];
    for (final String raw in comment.split('\n')) {
      String line = raw.trim();
      if (line.startsWith('///')) {
        line = line.substring(3);
      } else if (line.startsWith('/**') || line.startsWith('*/')) {
        continue;
      } else if (line.startsWith('*')) {
        line = line.substring(1);
      }
      line = line.trim();
      if (line.isEmpty) {
        if (lines.isNotEmpty) break;
        continue;
      }
      if (line.startsWith('{@')) continue;
      lines.add(line);
    }
    final String text = lines.join(' ');
    if (text.isEmpty) return null;
    return text.length <= max ? text : '${text.substring(0, max - 1)}…';
  }
}
