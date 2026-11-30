import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';

import '../engine.dart';
import '../engine_exception.dart';

/// What the IDE publishes about the live design session in
/// `.dart_tool/flutter_designer/session.json` (written by the VS Code
/// extension), so agents know what the user is looking at.
class SessionSnapshot {
  const SessionSnapshot(this.json);

  static const String relativePath = '.dart_tool/flutter_designer/session.json';

  /// Reads the snapshot of [projectRoot]; null when there is no live session.
  static SessionSnapshot? read(String projectRoot) {
    final File file = File(p.join(projectRoot, relativePath));
    if (!file.existsSync()) return null;
    try {
      final Object? data = jsonDecode(file.readAsStringSync());
      if (data is! Map<String, Object?> || data['active'] != true) return null;
      return SessionSnapshot(data);
    } on FormatException {
      return null;
    }
  }

  final Map<String, Object?> json;

  String? get vmServiceUri => json['vmServiceUri'] as String?;

  /// `designer` (full runtime) or `inspector` (basic mode).
  String? get runtime => json['runtime'] as String?;
  String? get mode => json['mode'] as String?;
  Map<String, Object?>? get selection => (json['selection'] as Map?)?.cast<String, Object?>();

  /// Files with unsaved changes in the editor (agents must not overwrite them).
  Set<String> get dirtyFiles => <String>{
    for (final Object? f in (json['dirtyFiles'] as List<Object?>?) ?? const <Object?>[]) p.normalize('$f').toLowerCase(),
  };

  bool isDirty(String path) => dirtyFiles.contains(p.normalize(path).toLowerCase());
}

/// Connection to the running debug app through its VM service: designer
/// service extensions (select, screenshot) and hot reload.
class LiveSession {
  LiveSession._(this.uri, this._service, this.isolateId, this.hasDesignerRuntime, this._services);

  static Future<LiveSession> connect(String uri) async {
    final VmService service = await vmServiceConnectUri(uri);
    try {
      final Map<String, String> services = <String, String>{};
      service.onServiceEvent.listen((Event e) {
        if (e.kind == EventKind.kServiceRegistered && e.service != null && e.method != null) services[e.service!] = e.method!;
        if (e.kind == EventKind.kServiceUnregistered && e.service != null) services.remove(e.service);
      });
      // Subscribing replays the services registered by flutter_tools (reloadSources).
      await service.streamListen(EventStreams.kService);
      final VM vm = await service.getVM();
      String? isolateId;
      bool designer = false;
      for (final IsolateRef ref in vm.isolates ?? const <IsolateRef>[]) {
        final Isolate isolate = await service.getIsolate(ref.id!);
        final List<String> extensions = isolate.extensionRPCs ?? const <String>[];
        if (extensions.contains('ext.flutter_designer.ping')) {
          isolateId = ref.id;
          designer = true;
          break;
        }
        if (extensions.any((String e) => e.startsWith('ext.flutter.'))) isolateId ??= ref.id;
      }
      if (isolateId == null) throw EngineException('noFlutterIsolate', 'The VM service at $uri runs no Flutter app.');
      await Future<void>.delayed(const Duration(milliseconds: 150));
      return LiveSession._(uri, service, isolateId, designer, services);
    } catch (_) {
      await service.dispose();
      rethrow;
    }
  }

  final String uri;
  final VmService _service;
  final String isolateId;

  /// The app runs the designer runtime (full session); otherwise only the
  /// Flutter Inspector extensions exist (basic mode).
  final bool hasDesignerRuntime;
  final Map<String, String> _services;

  /// Calls `ext.flutter_designer.<method>`.
  Future<Map<String, Object?>> designer(String method, [Map<String, String> args = const <String, String>{}]) async {
    if (!hasDesignerRuntime) {
      throw EngineException('needsDesignSession', 'This needs the full design session ("Flutter Designer: Start Design Session").');
    }
    try {
      final Response response = await _service.callServiceExtension('ext.flutter_designer.$method', isolateId: isolateId, args: args);
      return (response.json ?? const <String, Object?>{}).cast<String, Object?>();
    } on RPCError catch (e) {
      throw EngineException('runtimeError', 'ext.flutter_designer.$method failed: ${e.details ?? e.message}');
    }
  }

  /// Hot reload through flutter_tools (recompiles), falling back to the VM.
  Future<void> reload() async {
    final String? method = _services['reloadSources'];
    if (method != null) {
      await _service.callMethod(method, isolateId: isolateId);
      return;
    }
    final ReloadReport report = await _service.reloadSources(isolateId);
    if (report.success != true) throw EngineException('reloadFailed', 'Hot reload was rejected by the VM.');
    await _service.callServiceExtension('ext.flutter.reassemble', isolateId: isolateId);
  }

  Future<void> dispose() => _service.dispose();
}

/// Everything the agent tools work on: the project, its code engine (opened
/// on first use) and the live session, if any.
class AgentWorkspace {
  AgentWorkspace({required String projectRoot, this.sdkPath}) : projectRoot = p.normalize(p.absolute(projectRoot));

  final String projectRoot;
  final String? sdkPath;

  DesignerCodeEngine? _engine;
  DesignerCodeEngine get engine => _engine ??= DesignerCodeEngine.open(projectRoot: projectRoot, sdkPath: sdkPath);

  String? _attachedUri;
  LiveSession? _live;

  /// Uses [uri] for the live session instead of the IDE's (agents that run
  /// `flutter run` themselves).
  Future<void> attach(String uri) async {
    await _live?.dispose();
    _live = null;
    _attachedUri = uri;
    await live();
  }

  SessionSnapshot? get snapshot => SessionSnapshot.read(projectRoot);

  /// The live session, connecting on demand; null when no app is running.
  Future<LiveSession?> live() async {
    final String? uri = _attachedUri ?? snapshot?.vmServiceUri;
    if (uri == null) return null;
    if (_live != null && _live!.uri == uri) return _live;
    await _live?.dispose();
    _live = null;
    try {
      return _live = await LiveSession.connect(uri);
    } on Object {
      return null; // stale snapshot: the app is gone
    }
  }

  Future<LiveSession> requireLive() async =>
      await live() ??
      (throw EngineException(
        'noLiveSession',
        'No running app. Start one with "Flutter Designer: Start Design Session" in VS Code, or call attach with a VM service URI.',
      ));

  /// Absolute path of a project file given relative to the project root (or
  /// absolute); refuses paths outside the project.
  String resolve(String file) {
    final String path = p.normalize(p.isAbsolute(file) ? file : p.join(projectRoot, file));
    if (!p.isWithin(projectRoot, path)) throw EngineException('outsideProject', '$file is outside the project ($projectRoot).');
    return path;
  }

  String relative(String path) => p.relative(path, from: projectRoot).replaceAll(r'\', '/');

  Future<void> dispose() async {
    await _live?.dispose();
    await _engine?.dispose();
  }
}

/// The folder containing `pubspec.yaml` at or above [start], or null.
String? findProjectRoot(String start) {
  String dir = p.normalize(p.absolute(start));
  for (;;) {
    if (File(p.join(dir, 'pubspec.yaml')).existsSync()) return dir;
    final String parent = p.dirname(dir);
    if (parent == dir) return null;
    dir = parent;
  }
}
