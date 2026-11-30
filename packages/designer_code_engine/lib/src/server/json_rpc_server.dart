import 'dart:async';
import 'dart:convert';

import '../engine_exception.dart';

typedef RpcHandler = Future<Object?> Function(Map<String, Object?> params);

/// Minimal JSON-RPC 2.0 server with LSP-style `Content-Length` framing.
///
/// Transport-only responsibility: framing, dispatch and error mapping.
/// Requests are processed strictly in order, because edits use analyzer
/// overlays that must not interleave.
class JsonRpcServer {
  JsonRpcServer({required Stream<List<int>> input, required StreamSink<List<int>> output, this.log})
    : _input = input,
      _output = output;

  final Stream<List<int>> _input;
  final StreamSink<List<int>> _output;
  final void Function(String message)? log;
  final Map<String, RpcHandler> _handlers = <String, RpcHandler>{};
  final List<int> _buffer = <int>[];
  Future<void> _queue = Future<void>.value();
  final Completer<void> _done = Completer<void>();

  void register(String method, RpcHandler handler) => _handlers[method] = handler;

  /// Completes when the input closes or [close] is called.
  Future<void> get done => _done.future;

  void listen() {
    _input.listen(
      (List<int> chunk) {
        _buffer.addAll(chunk);
        _drain();
      },
      onDone: close,
      onError: (Object e) => log?.call('input error: $e'),
    );
  }

  void close() {
    if (!_done.isCompleted) _done.complete();
  }

  void _drain() {
    while (true) {
      final int headerEnd = _indexOf(_buffer, const <int>[13, 10, 13, 10]);
      if (headerEnd < 0) return;
      final String header = ascii.decode(_buffer.sublist(0, headerEnd), allowInvalid: true);
      final RegExpMatch? match = RegExp(r'Content-Length:\s*(\d+)', caseSensitive: false).firstMatch(header);
      if (match == null) {
        _buffer.removeRange(0, headerEnd + 4);
        continue;
      }
      final int length = int.parse(match.group(1)!);
      final int bodyStart = headerEnd + 4;
      if (_buffer.length < bodyStart + length) return;
      final String body = utf8.decode(_buffer.sublist(bodyStart, bodyStart + length));
      _buffer.removeRange(0, bodyStart + length);
      _enqueue(body);
    }
  }

  void _enqueue(String body) {
    _queue = _queue.then((_) => _handle(body)).catchError((Object e) => log?.call('handler failure: $e'));
  }

  Future<void> _handle(String body) async {
    Object? id;
    try {
      final Object? message = jsonDecode(body);
      if (message is! Map) throw EngineException('invalidRequest', 'Not a JSON object');
      id = message['id'];
      final Object? method = message['method'];
      if (method is! String) throw EngineException('invalidRequest', 'Missing method');
      final RpcHandler? handler = _handlers[method];
      if (handler == null) {
        if (id != null) _error(id, -32601, 'Method not found: $method');
        return;
      }
      final Object? params = message['params'];
      final Stopwatch watch = Stopwatch()..start();
      final Object? result = await handler(params is Map ? params.cast<String, Object?>() : <String, Object?>{});
      log?.call('$method ${watch.elapsedMilliseconds}ms');
      if (id != null) _send(<String, Object?>{'jsonrpc': '2.0', 'id': id, 'result': result});
    } on EngineException catch (e) {
      log?.call('engine error ${e.code}: ${e.message}');
      if (id != null) _error(id, -32000, e.message, data: e.toJson());
    } catch (e, stack) {
      log?.call('internal error: $e\n$stack');
      if (id != null) _error(id, -32603, '$e', data: <String, Object?>{'code': 'internal', 'stack': '$stack'});
    }
  }

  void _error(Object id, int code, String message, {Object? data}) => _send(<String, Object?>{
    'jsonrpc': '2.0',
    'id': id,
    'error': <String, Object?>{'code': code, 'message': message, 'data': ?data},
  });

  /// Sends a notification to the client.
  void notify(String method, Object? params) =>
      _send(<String, Object?>{'jsonrpc': '2.0', 'method': method, 'params': params});

  void _send(Map<String, Object?> message) {
    final List<int> body = utf8.encode(jsonEncode(message));
    _output.add(ascii.encode('Content-Length: ${body.length}\r\n\r\n'));
    _output.add(body);
  }

  static int _indexOf(List<int> data, List<int> pattern) {
    outer:
    for (int i = 0; i <= data.length - pattern.length; i++) {
      for (int j = 0; j < pattern.length; j++) {
        if (data[i + j] != pattern[j]) continue outer;
      }
      return i;
    }
    return -1;
  }
}
