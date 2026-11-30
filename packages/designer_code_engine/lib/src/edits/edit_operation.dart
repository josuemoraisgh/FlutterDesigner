import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer_plugin/protocol/protocol_common.dart' show SourceEdit, SourceFileEdit;
import 'package:analyzer_plugin/utilities/change_builder/change_builder_core.dart';
import 'package:analyzer_plugin/utilities/change_builder/change_builder_dart.dart';

import '../binding/binding_service.dart';
import '../engine_exception.dart';
import '../model/widget_node.dart';
import '../registry/widget_registry.dart';
import '../values/value_codec.dart';
import 'name_qualifier.dart';
import 'text_edit.dart';

/// Everything an [EditOperation] may use while planning an edit of one file.
class EditContext {
  EditContext({
    required this.unit,
    required this.codecs,
    required this.registry,
    required this.families,
    required this.bindings,
  });

  final ResolvedUnitResult unit;
  final ValueCodecRegistry codecs;
  final WidgetRegistry registry;
  final LibraryFamilyResolver families;

  /// Data binding and state-management actions at a widget.
  final BindingService bindings;

  String get path => unit.path;
  String get content => unit.content;

  late final NodeLocator locator = NodeLocator(unit.unit);

  /// Resolves a target spec: `{line, column}` (1-based creation location) or
  /// `{offset}`.
  WidgetNode requireNode(Object? target, {String role = 'target'}) {
    final WidgetNode? node = findNode(target);
    if (node == null) {
      throw EngineException('nodeNotFound', 'No widget constructor call at $role $target in $path');
    }
    return node;
  }

  WidgetNode? findNode(Object? target) {
    if (target is! Map) throw EngineException('invalidParams', 'Expected a target object, got $target');
    final Object? offset = target['offset'];
    if (offset is int) return locator.atCreationOffset(offset) ?? locator.enclosing(offset);
    final Object? line = target['line'];
    final Object? column = target['column'];
    if (line is! int || column is! int) {
      throw EngineException('invalidParams', 'A target needs {line, column} or {offset}: $target');
    }
    final int at;
    try {
      at = LineColumn.offsetOf(unit.lineInfo, line, column);
    } on RangeError {
      return null;
    }
    return locator.atCreationOffset(at);
  }

  /// Builds edits with the analyzer_plugin change builder, which manages
  /// import directives correctly. [build] receives the file builder and a
  /// [NameQualifier] that adds imports on demand.
  Future<List<TextEdit>> buildEdits(void Function(DartFileEditBuilder builder, NameQualifier names) build) async {
    final ChangeBuilder changeBuilder = ChangeBuilder(session: unit.session);
    await changeBuilder.addDartFileEdit(path, (DartFileEditBuilder builder) {
      build(builder, FileNameQualifier(unit: unit, builder: builder, families: families));
    });
    return <TextEdit>[
      for (final SourceFileEdit fileEdit in changeBuilder.sourceChange.edits)
        for (final SourceEdit e in fileEdit.edits) TextEdit(e.offset, e.length, e.replacement),
    ];
  }
}

/// What an operation decided.
sealed class OperationOutcome {
  const OperationOutcome();
}

/// Concrete edits plus where the affected widget will be afterwards.
class PlannedEdit extends OperationOutcome {
  const PlannedEdit({required this.edits, required this.label, this.anchor});

  final List<TextEdit> edits;

  /// Human label for undo history, e.g. `Set width = 200`.
  final String label;

  /// Where the widget to select after the edit is, in the *edited* text
  /// (constructor-name offset, before formatting).
  final int? anchor;
}

/// The edit is ambiguous; the IDE must ask the user and retry with one of
/// the [options] as `strategy`.
class NeedsDecision extends OperationOutcome {
  const NeedsDecision({required this.message, required this.options});

  final String message;
  final List<DecisionOption> options;
}

class DecisionOption {
  const DecisionOption(this.id, this.label, {this.description});

  final String id;
  final String label;
  final String? description;

  Map<String, Object?> toJson() => <String, Object?>{'id': id, 'label': label, 'description': ?description};
}

/// A semantic edit (insert widget, set property, wrap…).
///
/// Each operation is a separate class registered by name in the transaction
/// runner, so new operations are added without modifying existing ones.
abstract class EditOperation {
  const EditOperation();

  /// Name used on the wire (`setProperty`, `insertWidget`…).
  String get name;

  Future<OperationOutcome> plan(EditContext context, Map<String, Object?> params);
}

/// Parameter helpers shared by operations.
extension Params on Map<String, Object?> {
  String requireString(String key) {
    final Object? value = this[key];
    if (value is! String || value.isEmpty) throw EngineException('invalidParams', 'Missing string parameter "$key"');
    return value;
  }

  String? optionalString(String key) {
    final Object? value = this[key];
    return value is String && value.isNotEmpty ? value : null;
  }

  Map<String, Object?> requireMap(String key) {
    final Object? value = this[key];
    if (value is! Map) throw EngineException('invalidParams', 'Missing object parameter "$key"');
    return value.cast<String, Object?>();
  }

  Map<String, Object?>? optionalMap(String key) {
    final Object? value = this[key];
    return value is Map ? value.cast<String, Object?>() : null;
  }
}
