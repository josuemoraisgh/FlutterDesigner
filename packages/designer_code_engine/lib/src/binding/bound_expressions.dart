import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/element/element.dart';

/// Recognizes property values that read state (a binding, §20) rather than
/// a constant: `widget.titulo`, `'$_count'`, `cliente?.nome ?? ''`,
/// `context.watch<Cart>().total`, `ref.watch(p)`. Read-only, syntactic plus
/// element checks; used to show the value as bound in the property editor.
abstract final class BoundExpressions {
  static bool isBinding(Expression expression) {
    final Expression e = expression.unParenthesized;
    return switch (e) {
      SimpleIdentifier() => _readsState(e.element),
      PrefixedIdentifier() => _readsState(e.element) || (_readsState(e.prefix.element) && e.element is! MethodElement),
      PropertyAccess() => _isChain(e.target),
      StringInterpolation() =>
        e.elements.whereType<InterpolationExpression>().isNotEmpty &&
            e.elements.whereType<InterpolationExpression>().every((InterpolationExpression i) => isBinding(i.expression)),
      BinaryExpression() => e.operator.type == TokenType.QUESTION_QUESTION && isBinding(e.leftOperand),
      MethodInvocation() => _isWatch(e) || (_isConversion(e.methodName.name) && e.target != null && isBinding(e.target!)),
      _ => false,
    };
  }

  static bool _isChain(Expression? target) => target != null && (isBinding(target) || _isWatchCall(target));

  static bool _isWatchCall(Expression e) => e is MethodInvocation && _isWatch(e);

  /// `context.watch<T>()`, `context.select(…)`, `ref.watch(p)`.
  static bool _isWatch(MethodInvocation e) => const <String>{'watch', 'select'}.contains(e.methodName.name);

  static bool _isConversion(String name) => const <String>{'toString', 'toDouble', 'toInt', 'toStringAsFixed'}.contains(name);

  /// Locals, parameters, instance members and non-const top-level variables
  /// (not static/const values such as `Colors.red` or `kPadding`).
  static bool _readsState(Element? element) {
    if (element is LocalVariableElement || element is FormalParameterElement) return true;
    if (element is GetterElement) {
      if (element.isStatic) return false;
      final PropertyInducingElement variable = element.variable;
      if (variable is TopLevelVariableElement) return !variable.isConst;
      return true;
    }
    return false;
  }
}
