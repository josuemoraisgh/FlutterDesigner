import 'package:designer_code_engine/designer_code_engine.dart';
import 'package:path/path.dart' as p;

/// Shared engine over the fixture Flutter project (resolution is expensive,
/// so one instance serves the whole test file).
class EngineFixture {
  EngineFixture._(this.engine);

  static final String root = p.normalize(p.absolute('test/fixtures/sample_app'));

  /// A virtual file: tests pass its content explicitly (editor overlay).
  static final String screen = p.join(root, 'lib', 'screens', 'designer_test_screen.dart');

  final DesignerCodeEngine engine;

  static EngineFixture open() => EngineFixture._(DesignerCodeEngine.open(projectRoot: root));

  /// Creation location (1-based) of the [occurrence]-th [needle] in [content],
  /// i.e. what the runtime reports for a widget constructed there.
  static Map<String, Object?> loc(String content, String needle, {int occurrence = 0}) {
    int index = -1;
    for (int i = 0; i <= occurrence; i++) {
      index = content.indexOf(needle, index + 1);
      if (index < 0) throw StateError('"$needle" #$occurrence not found');
    }
    return LineColumn.of(content, index).toJson();
  }

  Future<Map<String, Object?>> edit(String content, String operation, Map<String, Object?> params) =>
      engine.edit(screen, content: content, operation: operation, params: params);

  Future<Map<String, Object?>> describe(String content, String needle, {int occurrence = 0}) =>
      engine.describeWidget(screen, content: content, target: loc(content, needle, occurrence: occurrence));

  /// Runs an edit expected to succeed and returns the new content.
  Future<String> apply(String content, String operation, Map<String, Object?> params) async {
    final Map<String, Object?> result = await edit(content, operation, params);
    if (result['status'] != 'ok') throw StateError('Expected ok, got $result');
    return result['newContent']! as String;
  }
}

/// Wraps a build body into a formatted screen file.
String screenFile(String imports, String body) => '''
$imports

class DesignerTestScreen extends StatelessWidget {
  const DesignerTestScreen({super.key});

  void salvar() {}

  @override
  Widget build(BuildContext context) {
    return $body;
  }
}
''';
