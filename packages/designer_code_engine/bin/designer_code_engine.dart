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
///
/// MCP server for AI agents (stdio, newline-delimited JSON-RPC):
///
///     dart run designer_code_engine mcp [--project <projectRoot>] [--sdk <dart-sdk-path>]
Future<void> main(List<String> args) async {
  String? option(String name) {
    final int i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  if (args.isNotEmpty && args.first == 'mcp') {
    final String? root = option('--project') ?? findProjectRoot(Directory.current.path);
    if (root == null) {
      stderr.writeln('[mcp] No Flutter project (pubspec.yaml) at or above ${Directory.current.path}; pass --project <root>.');
      exit(64);
    }
    final AgentWorkspace workspace = AgentWorkspace(projectRoot: root, sdkPath: option('--sdk') ?? AnalyzerWorkspace.defaultSdkPath());
    final McpServer<AgentWorkspace> server = McpServer<AgentWorkspace>(
      name: 'flutter-designer',
      title: 'Flutter Designer',
      version: engineVersion,
      tools: designerTools(),
      context: workspace,
      instructions: designerInstructions,
      log: (String m) => stderr.writeln('[mcp] $m'),
    );
    stderr.writeln('[mcp] Flutter Designer MCP server for $root');
    await server.serve();
    await workspace.dispose();
    exit(0);
  }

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

  final String? sdkPath = option('--sdk');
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
