import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';

import '../analysis/analysis_workspace.dart';
import '../binding/binding_service.dart';
import '../engine_exception.dart';
import '../registry/widget_registry.dart';
import '../values/value_codec.dart';
import 'const_repair.dart';
import 'edit_operation.dart';
import 'formatting.dart';
import 'name_qualifier.dart';
import 'text_edit.dart';
import 'validation.dart';

/// Runs one semantic edit as a transaction:
///
///   resolve (with the editor's unsaved content) → plan (operation) → apply
///   in memory → validate (new analysis errors?) → repair const contexts →
///   re-validate → format (if the file was clean) → result.
///
/// Nothing is written to disk: the IDE applies the returned content as one
/// workspace edit (undoable), saves and hot-reloads. A rejected candidate is
/// simply never applied (rollback by construction).
class EditTransactionRunner {
  EditTransactionRunner({
    required this.workspace,
    required List<EditOperation> operations,
    required this.codecs,
    required this.registry,
    required this.families,
    required this.formatting,
    required this.bindings,
  }) : _operations = <String, EditOperation>{for (final EditOperation o in operations) o.name: o},
       _validator = EditValidator(workspace);

  final AnalysisWorkspace workspace;
  final Map<String, EditOperation> _operations;
  final ValueCodecRegistry codecs;
  final WidgetRegistry registry;
  final LibraryFamilyResolver families;
  final FormattingPolicy formatting;
  final BindingService bindings;
  final EditValidator _validator;

  Iterable<String> get operationNames => _operations.keys;

  Future<Map<String, Object?>> run({
    required String path,
    String? content,
    required String operation,
    required Map<String, Object?> params,
  }) async {
    final EditOperation? op = _operations[operation];
    if (op == null) throw EngineException('unknownOperation', 'Unknown edit operation "$operation"');
    final String original = content ?? workspace.read(path);

    return workspace.withContent(path, original, () async {
      final ResolvedUnitResult unit = await workspace.resolve(path);
      final EditContext context = EditContext(unit: unit, codecs: codecs, registry: registry, families: families, bindings: bindings);

      final OperationOutcome outcome;
      try {
        outcome = await op.plan(context, params);
      } on EngineException catch (e) {
        return <String, Object?>{'status': 'refused', ...e.toJson()};
      }

      switch (outcome) {
        case NeedsDecision():
          return <String, Object?>{
            'status': 'needsDecision',
            'message': outcome.message,
            'options': <Map<String, Object?>>[for (final DecisionOption o in outcome.options) o.toJson()],
          };
        case PlannedEdit(edits: final List<TextEdit> edits) when edits.isEmpty:
          return <String, Object?>{'status': 'noChange', 'label': outcome.label};
        case PlannedEdit():
          return _commit(path, original, unit, outcome);
      }
    });
  }

  Future<Map<String, Object?>> _commit(String path, String original, ResolvedUnitResult unit, PlannedEdit plan) async {
    final List<Diagnostic> errorsBefore = EditValidator.errorsOf(unit);
    String candidate = TextEdits.apply(original, plan.edits);
    int? anchor = plan.anchor;

    ValidationResult validation = await _validator.validate(path, errorsBefore, candidate);
    bool constRepaired = false;
    if (!validation.ok && validation.newErrors.every(ConstRepair.isConstError)) {
      final (String, int?)? repaired = await _repairConst(path, candidate, validation, anchor);
      if (repaired != null) {
        candidate = repaired.$1;
        anchor = repaired.$2;
        constRepaired = true;
        validation = await _validator.validate(path, errorsBefore, candidate);
      }
    }
    if (!validation.ok) {
      return <String, Object?>{
        'status': 'rejected',
        'label': plan.label,
        'message': 'The edit would introduce analysis errors, so it was not applied.',
        'diagnostics': validation.describe(),
      };
    }

    final (String formatted, bool didFormat) = formatting.apply(
      original: original,
      candidate: candidate,
      languageVersion: unit.libraryElement.languageVersion.effective,
    );
    if (anchor != null && didFormat) anchor = TextEdits.mapThroughFormatting(candidate, formatted, anchor);

    final TextEdit diff = TextEdits.minimalDiff(original, formatted);
    return <String, Object?>{
      'status': 'ok',
      'label': plan.label,
      'newContent': formatted,
      'edit': diff.toJson(),
      'formatted': didFormat,
      'constRepaired': constRepaired,
      if (anchor != null) 'anchor': <String, Object?>{'offset': anchor, ...LineColumn.of(formatted, anchor).toJson()},
    };
  }

  Future<(String, int?)?> _repairConst(String path, String candidate, ValidationResult validation, int? anchor) async {
    final (List<TextEdit>, List<int>)? removal = ConstRepair.removeConst(validation.unit, validation.newErrors);
    if (removal == null) return null;
    final String withoutConst = TextEdits.apply(candidate, removal.$1);
    int? mapped = anchor == null ? null : TextEdits.mapOffset(removal.$1, anchor, stickToStart: true);
    final List<TextEdit> restore = await workspace.withContent(path, withoutConst, () async {
      final ResolvedUnitResult unit = await workspace.resolve(path);
      return ConstRepair.restoreConst(unit, removal.$2);
    });
    final String repaired = TextEdits.apply(withoutConst, restore);
    if (mapped != null) mapped = TextEdits.mapOffset(restore, mapped);
    return (repaired, mapped);
  }
}
