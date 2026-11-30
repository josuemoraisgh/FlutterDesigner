import 'dart:io';

import 'package:dart_style/dart_style.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:yaml/yaml.dart';

/// `formatter:` options of the project's analysis_options.yaml.
class FormatterOptions {
  const FormatterOptions({this.pageWidth, this.preserveTrailingCommas = false});

  factory FormatterOptions.load(String projectRoot) {
    final File file = File(p.join(projectRoot, 'analysis_options.yaml'));
    if (!file.existsSync()) return const FormatterOptions();
    try {
      final Object? yaml = loadYaml(file.readAsStringSync());
      final Object? formatter = yaml is YamlMap ? yaml['formatter'] : null;
      if (formatter is! YamlMap) return const FormatterOptions();
      final Object? width = formatter['page_width'];
      return FormatterOptions(
        pageWidth: width is int ? width : null,
        preserveTrailingCommas: formatter['trailing_commas'] == 'preserve',
      );
    } on YamlException {
      return const FormatterOptions();
    }
  }

  final int? pageWidth;
  final bool preserveTrailingCommas;
}

/// Decides how much formatting an edit may apply.
///
/// Rule: run `dart format` on the whole file only if the file was already
/// formatted before the edit (then the only diff is ours). Otherwise the
/// user's formatting is preserved and only our own inserted text is shaped
/// by [SourceLayout].
class FormattingPolicy {
  FormattingPolicy(this.options);

  final FormatterOptions options;

  DartFormatter _formatter(Version languageVersion) => DartFormatter(
    languageVersion: languageVersion,
    pageWidth: options.pageWidth,
    trailingCommas: options.preserveTrailingCommas ? TrailingCommas.preserve : TrailingCommas.automate,
  );

  /// Returns the formatted candidate and whether formatting was applied.
  (String, bool) apply({required String original, required String candidate, required Version languageVersion}) {
    final DartFormatter formatter = _formatter(languageVersion);
    try {
      if (formatter.format(original) != original) return (candidate, false);
      return (formatter.format(candidate), true);
    } on FormatterException {
      return (candidate, false);
    }
  }
}
