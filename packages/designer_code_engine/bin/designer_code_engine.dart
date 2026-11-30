import 'dart:convert';
import 'dart:io';

import 'package:designer_code_engine/designer_code_engine.dart';

/// Flutter Designer code engine.
///
/// Daemon mode (default): JSON-RPC 2.0 with `Content-Length` framing on
/// stdin/stdout; logs go to stderr. Started by the VS Code extension:
///
///     dart run designer_code_engine [--sdk <dart-sdk-path>] [--verbose]
///
/// CLI mode:
///
///     dart run designer_code_engine generate-entrypoint <projectRoot> [target]
///     dart run designer_code_engine project-info <projectRoot>
Future<void> main(List<String> args) async {
  if (args.isNotEmpty && args.first == 'generate-entrypoint') {
    final DesignerCodeEngine engine = DesignerCodeEngine.open(projectRoot: args.length > 1 ? args[1] : Directory.current.path);
    final Map<String, Object?> result = await engine.generateEntrypoint(target: args.length > 2 ? args[2] : 'lib/main.dart');
    stdout.writeln(result['path']);
    stdout.writeln('previews: ${(result['previews']! as Map<String, Object?>)['count']}');
    await engine.dispose();
    return;
  }
  if (args.isNotEmpty && args.first == 'project-info') {
    final ProjectInfo project = ProjectInfo.load(args.length > 1 ? args[1] : Directory.current.path);
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(project.toJson()));
    return;
  }

  final int sdkIndex = args.indexOf('--sdk');
  final String? sdkPath = sdkIndex >= 0 && sdkIndex + 1 < args.length ? args[sdkIndex + 1] : null;
  final bool verbose = args.contains('--verbose');

  final JsonRpcServer server = JsonRpcServer(
    input: stdin,
    output: stdout,
    log: verbose ? (String m) => stderr.writeln('[engine] $m') : null,
  );
  EngineApi(server, sdkPath: sdkPath).registerAll();
  server.listen();
  stderr.writeln('[engine] Flutter Designer code engine $engineVersion ready (protocol $engineProtocolVersion)');
  await server.done;
  await stdout.flush();
  exit(0);
}
