import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context.dart';
import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/file_system/file_system.dart';
import 'package:analyzer/file_system/overlay_file_system.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:path/path.dart' as p;

import '../engine_exception.dart';

/// Semantic analysis of the user's project.
///
/// Everything in the engine depends on this abstraction rather than on the
/// analyzer driver directly (Dependency Inversion), which keeps operations
/// testable and lets a future implementation delegate to the Dart Analysis
/// Server instead of an in-process analyzer.
abstract interface class AnalysisWorkspace {
  String get projectRoot;

  /// Fully resolved unit (AST + element model + diagnostics) for [path].
  Future<ResolvedUnitResult> resolve(String path);

  /// Current analysis session for [path].
  AnalysisSession sessionFor(String path);

  /// Runs [query] against a session with all pending file changes applied,
  /// retrying when files change concurrently (InconsistentAnalysisException).
  Future<T> query<T>(String path, Future<T> Function(AnalysisSession session) query);

  /// Runs [action] while [path] reads as [content] (unsaved editor buffer or
  /// candidate edit). The previous state is restored afterwards.
  Future<T> withContent<T>(String path, String content, Future<T> Function() action);

  /// Tells the analyzer that files changed on disk.
  void filesChanged(Iterable<String> paths);

  /// The package configuration changed (`pub get`): rebuilds the analysis
  /// contexts so newly resolved packages become visible.
  Future<void> packagesChanged();

  /// Reads the current content of [path] (overlay if any, else disk).
  String read(String path);

  Future<void> dispose();
}

/// [AnalysisWorkspace] backed by an in-process `package:analyzer` driver with
/// an overlay file system.
class AnalyzerWorkspace implements AnalysisWorkspace {
  AnalyzerWorkspace({required String projectRoot, String? sdkPath})
    : projectRoot = p.normalize(p.absolute(projectRoot)),
      // Normalized: the analyzer rejects `C:/x` (as passed by some shells).
      _sdkPath = _normalizeSdk(sdkPath ?? defaultSdkPath()) {
    _collection = _createCollection();
  }

  final String? _sdkPath;

  static String? _normalizeSdk(String? path) => path == null ? null : p.normalize(p.absolute(path));

  // The package configuration is read when a collection is created.
  AnalysisContextCollection _createCollection() => AnalysisContextCollection(
    includedPaths: <String>[projectRoot],
    resourceProvider: _overlay,
    sdkPath: _sdkPath,
  );

  @override
  Future<void> packagesChanged() async {
    final AnalysisContextCollection previous = _collection;
    _collection = _createCollection();
    await previous.dispose();
  }

  @override
  final String projectRoot;

  final OverlayResourceProvider _overlay = OverlayResourceProvider(PhysicalResourceProvider.INSTANCE);
  late AnalysisContextCollection _collection;
  int _stamp = 0;

  /// The Dart SDK of the running VM (`.../dart-sdk/bin/dart` -> `.../dart-sdk`).
  static String? defaultSdkPath() {
    final String exe = Platform.resolvedExecutable;
    final String name = p.basenameWithoutExtension(exe);
    if (name != 'dart') return null;
    return p.dirname(p.dirname(exe));
  }

  String _normalize(String path) => p.normalize(p.absolute(path));

  AnalysisContext _contextFor(String path) {
    try {
      return _collection.contextFor(_normalize(path));
    } on StateError {
      throw EngineException('outsideProject', 'File is not inside the analyzed project: $path');
    }
  }

  @override
  AnalysisSession sessionFor(String path) => _contextFor(path).currentSession;

  @override
  Future<T> query<T>(String path, Future<T> Function(AnalysisSession session) query) async {
    final AnalysisContext context = _contextFor(_normalize(path));
    for (int attempt = 0; ; attempt++) {
      await context.applyPendingFileChanges();
      try {
        return await query(context.currentSession);
      } on InconsistentAnalysisException {
        if (attempt >= 3) rethrow;
      }
    }
  }

  @override
  Future<ResolvedUnitResult> resolve(String path) async {
    final String file = _normalize(path);
    final AnalysisContext context = _contextFor(file);
    await context.applyPendingFileChanges();
    final SomeResolvedUnitResult result = await context.currentSession.getResolvedUnit(file);
    if (result is ResolvedUnitResult) return result;
    throw EngineException('cannotResolve', 'Unable to resolve $file ($result)');
  }

  @override
  Future<T> withContent<T>(String path, String content, Future<T> Function() action) async {
    final String file = _normalize(path);
    final bool hadOverlay = _overlay.hasOverlay(file);
    final String? previous = hadOverlay ? _overlay.getFile(file).readAsStringSync() : null;
    _setOverlay(file, content);
    try {
      return await action();
    } finally {
      if (previous != null) {
        _setOverlay(file, previous);
      } else {
        _overlay.removeOverlay(file);
        _contextFor(file).changeFile(file);
      }
    }
  }

  void _setOverlay(String file, String content) {
    _overlay.setOverlay(file, content: content, modificationStamp: ++_stamp);
    _contextFor(file).changeFile(file);
  }

  @override
  void filesChanged(Iterable<String> paths) {
    for (final String path in paths) {
      final String file = _normalize(path);
      try {
        _contextFor(file).changeFile(file);
      } on EngineException {
        // Outside the project: irrelevant.
      }
    }
  }

  @override
  String read(String path) {
    final File file = _overlay.getFile(_normalize(path));
    try {
      return file.readAsStringSync();
    } on FileSystemException catch (e) {
      throw EngineException('fileNotFound', 'Cannot read $path: ${e.message}');
    }
  }

  @override
  Future<void> dispose() => _collection.dispose();
}
