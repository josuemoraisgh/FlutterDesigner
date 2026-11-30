/// Structured error returned to the IDE (JSON-RPC error `data.code`).
class EngineException implements Exception {
  EngineException(this.code, this.message, {this.data});

  /// Stable machine-readable code, e.g. `nodeNotFound`, `invalidEdit`.
  final String code;
  final String message;
  final Object? data;

  Map<String, Object?> toJson() => <String, Object?>{'code': code, 'message': message, 'data': ?data};

  @override
  String toString() => 'EngineException($code): $message';
}
