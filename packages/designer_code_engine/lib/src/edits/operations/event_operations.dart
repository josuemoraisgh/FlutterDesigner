import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/source/source_range.dart';

import '../../analysis/flutter_types.dart';
import '../../engine_exception.dart';
import '../../model/widget_node.dart';
import '../edit_operation.dart';
import '../edit_support.dart';
import '../source_layout.dart';
import '../text_edit.dart';

/// `createEventHandler {target, name, methodName?}`
///
/// Creates a method in the enclosing class with the callback's exact
/// signature and points the event at it (`onPressed: _onSalvarPressed`).
/// An existing closure is *extracted* (its parameters and body move into the
/// method) instead of being discarded.
class CreateEventHandlerOperation extends EditOperation {
  const CreateEventHandlerOperation();

  @override
  String get name => 'createEventHandler';

  @override
  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params) async {
    final WidgetNode node = context.requireNode(params['target']);
    final String event = params.requireString('name');
    final FormalParameterElement? parameter = node.parameter(event);
    final DartType? type = parameter?.type;
    if (parameter == null || type is! FunctionType) {
      throw EngineException('notAnEvent', '${node.displayName}.$event is not a callback parameter.');
    }
    final ClassDeclaration? cls = node.expression.thisOrAncestorOfType<ClassDeclaration>();
    final ClassBody? body = cls?.body;
    if (cls == null || body is! BlockClassBody) {
      throw EngineException('noEnclosingClass', 'Handlers can only be created inside a widget or State class.');
    }

    final Expression? existing = node.argumentFor(parameter)?.unParenthesized;
    if (existing != null && existing is! NullLiteral && existing is! FunctionExpression) {
      throw EngineException(
        'handlerExists',
        '$event is already `${existing.toSource()}`. Use "Go to handler" or edit it as an expression.',
      );
    }

    final DartType returnType = type.returnType;
    final bool isAsync = returnType.isDartAsyncFuture;
    if (returnType is! VoidType && !isAsync && !returnType.isDartCoreNull) {
      throw EngineException('unsupportedSignature', 'Callbacks returning ${returnType.getDisplayString()} are not supported yet.');
    }

    final Set<String> taken = <String>{
      for (final ClassMember m in body.members)
        if (m is MethodDeclaration)
          m.name.lexeme
        else if (m is FieldDeclaration)
          for (final VariableDeclaration v in m.fields.variables) v.name.lexeme,
    };
    String methodName = params.optionalString('methodName') ?? _suggestName(node, event);
    if (params.optionalString('methodName') == null) {
      final String base = methodName;
      for (int i = 2; taken.contains(methodName); i++) {
        methodName = '$base$i';
      }
    } else if (taken.contains(methodName)) {
      throw EngineException('nameTaken', '${cls.namePart.typeName.lexeme} already has a member named $methodName.');
    }

    final String indent = body.members.isEmpty
        ? '${SourceLayout.indentOfLine(context.content, cls.offset)}  '
        : SourceLayout.indentOfLine(context.content, body.members.first.offset);
    final List<FormalParameterElement> positional = type.formalParameters.where((FormalParameterElement p) => p.isPositional).toList();
    final FunctionExpression? closure = existing is FunctionExpression ? existing : null;
    final List<String> closureNames = <String>[
      for (final FormalParameter p in closure?.parameters?.parameters ?? const <FormalParameter>[]) p.name?.lexeme ?? '_',
    ];
    final String parameters = <String>[
      for (int i = 0; i < positional.length; i++)
        '${positional[i].type.getDisplayString()} ${i < closureNames.length ? closureNames[i] : (positional[i].name?.isNotEmpty ?? false) ? positional[i].name : (i == 0 ? 'value' : 'value$i')}',
    ].join(', ');
    final String signature = '${isAsync ? 'Future<void>' : 'void'} $methodName($parameters)${isAsync || closure?.body.isAsynchronous == true ? ' async' : ''}';
    final String methodBody = _body(context, closure, indent, event);
    final String method = '\n$indent$signature $methodBody\n';

    final List<TextEdit> planned = <TextEdit>[
      TextEdit.insert(SourceLayout.startOfLine(context.content, body.rightBracket.offset), method),
      if (existing != null)
        TextEdit(existing.offset, existing.length, methodName)
      else
        SourceLayout.insert(
          context.content,
          SeparatedSequence.arguments(node.arguments),
          '$event: $methodName',
          before: SourceLayout.insertionAnchorForNamedArgument(node.arguments, isChildSlot: false),
        ),
    ];
    final List<TextEdit> edits = await context.buildEdits((builder, _) {
      for (final TextEdit e in planned) {
        builder.addSimpleReplacement(SourceRange(e.offset, e.length), e.replacement);
      }
    });
    return PlannedEdit(
      edits: edits,
      label: closure == null ? 'Create handler $methodName' : 'Extract $event into $methodName',
      anchor: TextEdits.mapOffset(edits, node.creationOffset, stickToStart: true),
    );
  }

  String _body(EditContext context, FunctionExpression? closure, String indent, String event) {
    if (closure == null) return '{\n$indent  // TODO: handle $event.\n$indent}';
    final FunctionBody body = closure.body;
    if (body is BlockFunctionBody) {
      final String block = EditSupport.sourceOf(context, body.block);
      // Re-indent the block from its original column to the method's.
      final String original = SourceLayout.indentOfLine(context.content, body.block.offset);
      return block.split('\n').map((String l) => l.startsWith(original) ? '$indent${l.substring(original.length)}' : l).join('\n').trimLeft();
    }
    if (body is ExpressionFunctionBody) {
      return '{\n$indent  ${EditSupport.sourceOf(context, body.expression)};\n$indent}';
    }
    return '{}';
  }

  /// `_onSalvarPressed` for `ElevatedButton(child: Text('Salvar'), onPressed: …)`.
  String _suggestName(WidgetNode node, String event) {
    final String suffix = event.startsWith('on') ? event.substring(2) : _capitalize(event);
    String subject = node.className;
    for (final Argument a in node.arguments.arguments) {
      final Expression value = a is NamedArgument ? a.argumentExpression : a as Expression;
      final Expression v = value.unParenthesized;
      if (v is InstanceCreationExpression && FlutterTypes.isWidget(v.staticType) && v.constructorName.type.name.lexeme == 'Text') {
        final List<Expression> args = v.argumentList.arguments.whereType<Expression>().toList();
        if (args.isNotEmpty && args.first is SimpleStringLiteral) {
          final String words = (args.first as SimpleStringLiteral).value.replaceAll(RegExp(r'[^A-Za-z0-9 ]'), ' ').trim();
          if (words.isNotEmpty && RegExp(r'^[A-Za-z]').hasMatch(words)) {
            subject = words.split(RegExp(r'\s+')).map(_capitalize).join();
          }
        }
      }
    }
    return '_on$subject$suffix';
  }

  static String _capitalize(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1).toLowerCase();
}
