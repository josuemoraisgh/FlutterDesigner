import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../engine_exception.dart';

/// Result of an MCP tool call: text for the model plus optional structured
/// data and images.
class McpToolResult {
  const McpToolResult._(this.content, {this.structured, this.isError = false});

  /// JSON result: rendered as indented text (what models read) and as
  /// `structuredContent`.
  factory McpToolResult.json(Map<String, Object?> data, {String? summary}) => McpToolResult._(
    <Map<String, Object?>>[
      if (summary != null) <String, Object?>{'type': 'text', 'text': summary},
      <String, Object?>{'type': 'text', 'text': const JsonEncoder.withIndent('  ').convert(data)},
    ],
    structured: data,
  );

  factory McpToolResult.image(String base64Png, {String? caption, Map<String, Object?>? data}) => McpToolResult._(
    <Map<String, Object?>>[
      if (caption != null) <String, Object?>{'type': 'text', 'text': caption},
      <String, Object?>{'type': 'image', 'data': base64Png, 'mimeType': 'image/png'},
    ],
    structured: data,
  );

  /// A failure the model should read and act on (not a protocol error).
  factory McpToolResult.error(String message, {Map<String, Object?>? data}) => McpToolResult._(
    <Map<String, Object?>>[
      <String, Object?>{'type': 'text', 'text': message},
      if (data != null) <String, Object?>{'type': 'text', 'text': const JsonEncoder.withIndent('  ').convert(data)},
    ],
    structured: data,
    isError: true,
  );

  final List<Map<String, Object?>> content;
  final Map<String, Object?>? structured;
  final bool isError;

  Map<String, Object?> toJson() => <String, Object?>{
    'content': content,
    'structuredContent': ?structured,
    'isError': isError,
  };
}

/// One MCP tool. Each tool is its own class registered in the server, so
/// tools are added without modifying the server or other tools.
abstract class McpTool<C> {
  const McpTool();

  String get name;
  String get title;

  /// What the tool does and when to use it (models read this).
  String get description;

  /// JSON Schema of the arguments.
  Map<String, Object?> get inputSchema;

  /// Does not change files or the running app.
  bool get readOnly => true;

  Future<McpToolResult> call(Map<String, Object?> arguments, C context);

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'title': title,
    'description': description,
    'inputSchema': inputSchema,
    'annotations': <String, Object?>{
      'title': title,
      'readOnlyHint': readOnly,
      'destructiveHint': false,
      'idempotentHint': readOnly,
      'openWorldHint': false,
    },
  };
}

/// Model Context Protocol server over stdio: newline-delimited JSON-RPC 2.0
/// (stdout carries only protocol messages; logs go to stderr).
class McpServer<C> {
  McpServer({
    required this.name,
    required this.title,
    required this.version,
    required List<McpTool<C>> tools,
    required this.context,
    this.instructions,
    Stream<List<int>>? input,
    IOSink? output,
    this.log,
  }) : _tools = <String, McpTool<C>>{for (final McpTool<C> t in tools) t.name: t},
       _input = input ?? stdin,
       _output = output ?? stdout;

  static const List<String> supportedProtocolVersions = <String>['2025-06-18', '2025-03-26', '2024-11-05'];

  final String name;
  final String title;
  final String version;
  final String? instructions;
  final C context;
  final void Function(String message)? log;
  final Map<String, McpTool<C>> _tools;
  final Stream<List<int>> _input;
  final IOSink _output;

  /// Serves until the input closes.
  Future<void> serve() async {
    await for (final String line in _input.transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.trim().isEmpty) continue;
      Map<String, Object?>? message;
      try {
        final dynamic decoded = jsonDecode(line);
        if (decoded is Map<String, Object?>) message = decoded;
      } on FormatException catch (e) {
        _send(<String, Object?>{'jsonrpc': '2.0', 'id': null, 'error': <String, Object?>{'code': -32700, 'message': 'Parse error: ${e.message}'}});
        continue;
      }
      if (message == null) continue;
      final Map<String, Object?>? response = await handle(message);
      if (response != null) _send(response);
    }
  }

  /// Handles one message; null for notifications.
  Future<Map<String, Object?>?> handle(Map<String, Object?> message) async {
    final Object? id = message['id'];
    final String? method = message['method'] as String?;
    if (id == null || method == null) return null; // notification or stray response
    final Map<String, Object?> params = (message['params'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
    try {
      final Map<String, Object?> result = switch (method) {
        'initialize' => _initialize(params),
        'ping' => const <String, Object?>{},
        'tools/list' => <String, Object?>{'tools': <Map<String, Object?>>[for (final McpTool<C> t in _tools.values) t.toJson()]},
        'tools/call' => await _call(params),
        _ => throw _RpcError(-32601, 'Method not found: $method'),
      };
      return <String, Object?>{'jsonrpc': '2.0', 'id': id, 'result': result};
    } on _RpcError catch (e) {
      return <String, Object?>{'jsonrpc': '2.0', 'id': id, 'error': <String, Object?>{'code': e.code, 'message': e.message}};
    }
  }

  Map<String, Object?> _initialize(Map<String, Object?> params) {
    final Object? requested = params['protocolVersion'];
    return <String, Object?>{
      'protocolVersion': supportedProtocolVersions.contains(requested) ? requested : supportedProtocolVersions.first,
      'capabilities': <String, Object?>{
        'tools': <String, Object?>{'listChanged': false},
      },
      'serverInfo': <String, Object?>{'name': name, 'title': title, 'version': version},
      'instructions': ?instructions,
    };
  }

  Future<Map<String, Object?>> _call(Map<String, Object?> params) async {
    final Object? toolName = params['name'];
    final McpTool<C>? tool = toolName is String ? _tools[toolName] : null;
    if (tool == null) throw _RpcError(-32602, 'Unknown tool: $toolName');
    final Map<String, Object?> arguments = (params['arguments'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
    final Stopwatch watch = Stopwatch()..start();
    try {
      final McpToolResult result = await tool.call(arguments, context);
      log?.call('${tool.name} ${result.isError ? 'failed' : 'ok'} in ${watch.elapsedMilliseconds}ms');
      return result.toJson();
    } on EngineException catch (e) {
      return McpToolResult.error('${e.code}: ${e.message}', data: e.toJson()).toJson();
    } on Object catch (e, stack) {
      log?.call('${tool.name} crashed: $e\n$stack');
      return McpToolResult.error('${tool.name} failed: $e').toJson();
    }
  }

  void _send(Map<String, Object?> message) => _output.writeln(jsonEncode(message));
}

class _RpcError implements Exception {
  _RpcError(this.code, this.message);

  final int code;
  final String message;
}
