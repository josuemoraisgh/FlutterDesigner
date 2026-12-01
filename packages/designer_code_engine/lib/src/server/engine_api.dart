import '../components/component_host_generator.dart';
import '../engine.dart';
import '../engine_exception.dart';
import 'json_rpc_server.dart';

/// Maps JSON-RPC methods onto [DesignerCodeEngine] (protocol adapter).
class EngineApi {
  EngineApi(this.server, {this.sdkPath});

  final JsonRpcServer server;
  final String? sdkPath;
  DesignerCodeEngine? _engine;

  DesignerCodeEngine get _requireEngine {
    final DesignerCodeEngine? engine = _engine;
    if (engine == null) throw EngineException('notInitialized', 'Call initialize first.');
    return engine;
  }

  void registerAll() {
    server
      ..register('initialize', (Map<String, Object?> p) async {
        await _engine?.dispose();
        final Object? root = p['projectRoot'];
        if (root is! String) throw EngineException('invalidParams', 'projectRoot is required');
        _engine = DesignerCodeEngine.open(projectRoot: root, sdkPath: (p['sdkPath'] as String?) ?? sdkPath);
        return _engine!.info();
      })
      ..register('shutdown', (_) async {
        await _engine?.dispose();
        _engine = null;
        server.close();
        return null;
      })
      ..register('describeWidget', (Map<String, Object?> p) => _requireEngine.describeWidget(
        _file(p),
        content: p['content'] as String?,
        target: _map(p, 'target'),
      ))
      ..register('copyWidget', (Map<String, Object?> p) => _requireEngine.copyWidget(
        _file(p),
        content: p['content'] as String?,
        target: _map(p, 'target'),
      ))
      ..register('bindings', (Map<String, Object?> p) => _requireEngine.bindings(
        _file(p),
        content: p['content'] as String?,
        target: _map(p, 'target'),
        name: (p['name'] as String?) ?? (throw EngineException('invalidParams', 'name is required')),
        path: <String>[for (final Object? s in (p['path'] as List<Object?>?) ?? const <Object?>[]) '$s'],
      ))
      ..register('eventActions', (Map<String, Object?> p) => _requireEngine.eventActions(
        _file(p),
        content: p['content'] as String?,
        target: _map(p, 'target'),
      ))
      ..register('outline', (Map<String, Object?> p) => _requireEngine.outline(_file(p), content: p['content'] as String?))
      ..register('edit', (Map<String, Object?> p) => _requireEngine.edit(
        _file(p),
        content: p['content'] as String?,
        operation: (p['operation'] as String?) ?? (throw EngineException('invalidParams', 'operation is required')),
        params: _map(p, 'params'),
      ))
      ..register('palette', (_) => _requireEngine.palette())
      ..register('discoverPackage', (Map<String, Object?> p) => _requireEngine.discoverPackage(p['package']! as String))
      ..register('wrappers', (_) => _requireEngine.wrappers())
      ..register('icons', (Map<String, Object?> p) => _requireEngine.icons((p['className'] as String?) ?? 'Icons'))
      ..register('projectInfo', (_) async => _requireEngine.projectInfo())
      ..register('generateEntrypoint', (Map<String, Object?> p) =>
          _requireEngine.generateEntrypoint(target: (p['target'] as String?) ?? 'lib/main.dart'))
      ..register('generatePreviews', (_) => _requireEngine.generatePreviews())
      ..register('componentHost', (Map<String, Object?> p) => _requireEngine.generateComponentHost(ComponentHostRequest(
        file: _file(p),
        name: (p['name'] as String?) ?? (throw EngineException('invalidParams', 'name is required')),
        environment: (p['environment'] as String?) ?? 'auto',
        scenario: p['scenario'] as String?,
        constructor: p['constructor'] as String?,
        target: (p['target'] as String?) ?? 'lib/main.dart',
        arguments: <String, String>{
          if (p['arguments'] != null)
            for (final MapEntry<String, Object?> e in _map(p, 'arguments').entries) e.key: '${e.value}',
        },
      )))
      ..register('components', (Map<String, Object?> p) async =>
          <String, Object?>{'components': await _requireEngine.components(query: p['query'] as String?, file: p['file'] as String?)})
      ..register('routes', (_) async => _requireEngine.routes())
      ..register('packages', (_) async => <String, Object?>{'packages': await _requireEngine.packageProfiles()})
      ..register('filesChanged', (Map<String, Object?> p) async {
        await _requireEngine.filesChanged(<String>[for (final Object? f in (p['files'] as List<Object?>? ?? const <Object?>[])) '$f']);
        return null;
      });
  }

  static String _file(Map<String, Object?> p) {
    final Object? file = p['file'];
    if (file is! String) throw EngineException('invalidParams', 'file is required');
    return file;
  }

  static Map<String, Object?> _map(Map<String, Object?> p, String key) {
    final Object? value = p[key];
    if (value is! Map) throw EngineException('invalidParams', '$key must be an object');
    return value.cast<String, Object?>();
  }
}
