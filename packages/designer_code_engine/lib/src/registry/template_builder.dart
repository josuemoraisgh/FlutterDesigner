import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../analysis/flutter_types.dart';
import '../values/codecs.dart';
import '../values/value_codec.dart';
import 'widget_definition.dart';

/// Renders designer templates into qualified Dart source for one target file:
///  * `@{Name}` / `@{Name|importId}`: a class or top-level name, qualified
///    (import added, prefixed on conflicts);
///  * `@use{Name|importId}`: renders nothing, makes `Name` resolvable
///    (extension methods such as provider's `context.watch`);
///  * `@arg{name}`: a value supplied by the user (a Dart expression), only
///    with [arguments].
abstract final class TemplateRenderer {
  static final RegExp _placeholder = RegExp(r'@\{([A-Za-z_$][A-Za-z0-9_$]*)(?:\|([^}]+))?\}');
  static final RegExp _use = RegExp(r'@use\{([A-Za-z_$][A-Za-z0-9_$]*)\|([^}]+)\}');
  static final RegExp _argument = RegExp(r'@arg\{([A-Za-z_$][A-Za-z0-9_$]*)\}');

  static String render(
    String template,
    NameQualifier names, {
    required String defaultImportId,
    Map<String, String> arguments = const <String, String>{},
  }) {
    final String withoutUses = template.replaceAllMapped(_use, (Match m) {
      names.require(m.group(1)!, importId: m.group(2)!);
      return '';
    });
    final String qualified = withoutUses.replaceAllMapped(_placeholder, (Match m) {
      return names.qualify(m.group(1)!, importId: m.group(2) ?? defaultImportId);
    });
    return qualified.replaceAllMapped(_argument, (Match m) {
      final String? value = arguments[m.group(1)!];
      if (value == null) throw ArgumentError('Missing value for "${m.group(1)}"');
      return value;
    });
  }

  /// Human-readable form (no imports): `@{Name|…}` → `Name`, uses removed,
  /// arguments shown as `‹name›`.
  static String display(String template) => template
      .replaceAll(_use, '')
      .replaceAllMapped(_placeholder, (Match m) => m.group(1)!)
      .replaceAllMapped(_argument, (Match m) => '‹${m.group(1)}›');

  /// Names of the `@arg{}` values [template] needs, in order.
  static List<String> argumentNames(String template) =>
      <String>{for (final Match m in _argument.allMatches(template)) m.group(1)!}.toList();

  /// Class names referenced by [template].
  static List<String> referencedClasses(String template) =>
      _placeholder.allMatches(template).map((Match m) => m.group(1)!).toList();
}

/// Builds instantiation templates for widgets discovered by the analyzer,
/// filling required parameters with safe design-time defaults and reporting
/// the ones that need user input (never generating invalid code silently).
abstract final class TemplateBuilder {
  /// Returns `(template, requiredInputs)` for [constructor] of [classElement].
  static (String, List<RequiredInput>) build(
    InterfaceElement classElement,
    ConstructorElement constructor, {
    required String importId,
  }) {
    final List<String> arguments = <String>[];
    final List<RequiredInput> inputs = <RequiredInput>[];
    for (final FormalParameterElement parameter in constructor.formalParameters) {
      if (!parameter.isRequired) continue;
      final String? name = parameter.name;
      if (name == null) continue;
      String? value = designTimeDefault(parameter.type, name);
      if (value == null) {
        // Keep the argument position; the IDE supplies the expression.
        inputs.add(RequiredInput(name: name, type: parameter.type.getDisplayString()));
        value = '@input{$name}';
      }
      arguments.add(parameter.isNamed ? '$name: $value' : value);
    }
    final String ctor = constructor.name == null || constructor.name == 'new' ? '' : '.${constructor.name}';
    final String className = classElement.name!;
    return ('@{$className|$importId}$ctor(${arguments.join(', ')})', inputs);
  }

  static bool _acceptsPlaceholder(InterfaceType type) {
    const ClassRef statelessWidget = ClassRef('package:flutter/src/widgets/framework.dart', 'StatelessWidget');
    return FlutterTypes.isExactly(type, FlutterTypes.widget) || FlutterTypes.isExactly(type, statelessWidget);
  }

  /// A literal that is valid for [type], or null when none is safe.
  static String? designTimeDefault(DartType type, String parameterName) {
    if (FlutterTypes.isNullable(type)) return 'null';
    if (type.isDartCoreString) return dartString(humanize(parameterName));
    if (type.isDartCoreBool) return 'false';
    if (type.isDartCoreInt || type.isDartCoreDouble || type.isDartCoreNum) return '0';
    if (type.isDartCoreList) return '[]';
    if (type.isDartCoreMap) return '{}';
    if (type.isDartCoreSet) return '{}';
    if (type is InterfaceType && type.element is EnumElement) {
      final EnumElement e = type.element as EnumElement;
      final String? first = e.constants.isEmpty ? null : e.constants.first.name;
      return first == null ? null : '@{${e.name}|${e.library.uri}}.$first';
    }
    if (FlutterTypes.isExactly(type, FlutterTypes.color)) return '@{Color|flutter:widgets}(0xFF9E9E9E)';
    // Placeholder only where a Placeholder fits (Widget, StatelessWidget):
    // not for StatefulWidget, PreferredSizeWidget or a specific class.
    if (type is InterfaceType && _acceptsPlaceholder(type)) {
      return '@{Placeholder|flutter:widgets}()';
    }
    if (type is FunctionType) {
      final DartType returnType = type.returnType;
      final bool returnsVoid = returnType is VoidType || returnType.isDartCoreNull;
      final bool returnsFutureVoid = returnType.isDartAsyncFuture &&
          returnType is InterfaceType &&
          (returnType.typeArguments.isEmpty || returnType.typeArguments.single is VoidType);
      if (!returnsVoid && !returnsFutureVoid && returnType is! DynamicType) return null;
      final int positional = type.formalParameters.where((FormalParameterElement p) => p.isPositional).length;
      final String params = List<String>.generate(positional, (int i) => i == 0 ? 'value' : 'value$i').join(', ');
      return returnsFutureVoid ? '($params) async {}' : '($params) {}';
    }
    return null;
  }

  /// `nomeCliente` -> `Nome Cliente`.
  static String humanize(String identifier) {
    final String spaced = identifier
        .replaceAll('_', ' ')
        .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (Match m) => '${m.group(1)} ${m.group(2)}')
        .trim();
    if (spaced.isEmpty) return identifier;
    return spaced[0].toUpperCase() + spaced.substring(1);
  }
}
