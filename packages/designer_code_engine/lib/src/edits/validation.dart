import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';

import '../analysis/analysis_workspace.dart';
import 'text_edit.dart';

/// Outcome of validating a candidate file content.
class ValidationResult {
  ValidationResult({required this.unit, required this.newErrors});

  /// Resolved candidate (valid only for reading; the overlay was restored).
  final ResolvedUnitResult unit;

  /// Errors present in the candidate that were not present before the edit.
  final List<Diagnostic> newErrors;

  bool get ok => newErrors.isEmpty;

  List<Map<String, Object?>> describe() => <Map<String, Object?>>[
    for (final Diagnostic d in newErrors)
      <String, Object?>{
        'code': d.diagnosticCode.lowerCaseName,
        'message': d.message,
        ...LineColumn.of(unit.content, d.offset).toJson(),
      },
  ];
}

/// Semantic validation of edits: a candidate is accepted only if it does not
/// introduce analysis *errors* (pre-existing errors are tolerated, so a file
/// that was already broken elsewhere can still be edited).
class EditValidator {
  EditValidator(this.workspace);

  final AnalysisWorkspace workspace;

  static List<Diagnostic> errorsOf(ResolvedUnitResult unit) =>
      unit.diagnostics.where((Diagnostic d) => d.severity == Severity.error).toList();

  Future<ValidationResult> validate(String path, List<Diagnostic> errorsBefore, String candidate) {
    return workspace.withContent(path, candidate, () async {
      final ResolvedUnitResult unit = await workspace.resolve(path);
      final Map<String, int> budget = <String, int>{};
      for (final Diagnostic d in errorsBefore) {
        budget.update(d.diagnosticCode.lowerCaseName, (int n) => n + 1, ifAbsent: () => 1);
      }
      final List<Diagnostic> fresh = <Diagnostic>[];
      for (final Diagnostic d in errorsOf(unit)) {
        final String code = d.diagnosticCode.lowerCaseName;
        final int remaining = budget[code] ?? 0;
        if (remaining > 0) {
          budget[code] = remaining - 1;
        } else {
          fresh.add(d);
        }
      }
      return ValidationResult(unit: unit, newErrors: fresh);
    });
  }
}
