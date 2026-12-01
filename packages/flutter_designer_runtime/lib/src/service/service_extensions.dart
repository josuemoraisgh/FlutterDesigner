import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../designer_controller.dart';
import '../overlay/viewport.dart';
import '../protocol.dart';
import '../tree/source_location.dart';

/// Thrown by handlers to return a structured protocol error.
class DesignerProtocolException implements Exception {
  DesignerProtocolException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'DesignerProtocolException($code): $message';
}

typedef DesignerHandler = FutureOr<Map<String, Object?>> Function(Map<String, String> params);

/// Registers a VM service extension. Abstracted so the protocol adapter can
/// be exercised in widget tests without a VM service (Dependency Inversion).
abstract interface class ServiceExtensionRegistrar {
  void register(String method, DesignerHandler handler);
}

class DeveloperServiceExtensionRegistrar implements ServiceExtensionRegistrar {
  const DeveloperServiceExtensionRegistrar();

  @override
  void register(String method, DesignerHandler handler) {
    developer.registerExtension('${DesignerProtocol.extensionPrefix}$method', (
      String _,
      Map<String, String> params,
    ) async {
      try {
        final Map<String, Object?> result = await handler(params);
        return developer.ServiceExtensionResponse.result(jsonEncode(result));
      } on DesignerProtocolException catch (e) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode(<String, Object?>{'code': e.code, 'message': e.message}),
        );
      } catch (e, stack) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          jsonEncode(<String, Object?>{'code': 'internal', 'message': '$e', 'stack': '$stack'}),
        );
      }
    });
  }
}

/// In-memory registrar: lets tests call handlers like the IDE would.
class InMemoryServiceExtensionRegistrar implements ServiceExtensionRegistrar {
  final Map<String, DesignerHandler> handlers = <String, DesignerHandler>{};

  @override
  void register(String method, DesignerHandler handler) => handlers[method] = handler;

  Future<Map<String, Object?>> call(String method, [Map<String, String> params = const <String, String>{}]) async {
    final DesignerHandler? handler = handlers[method];
    if (handler == null) throw StateError('No handler for $method');
    return handler(params);
  }
}

/// Protocol adapter: translates `ext.flutter_designer.*` calls into
/// [DesignerController] operations and serializes the results.
class DesignerServiceExtensions {
  DesignerServiceExtensions({required this.controller, required this.scope, this.pointerDispatcher});

  final DesignerController controller;
  final ProjectScope scope;

  /// Injects synthetic pointer events (automation / end-to-end tests).
  final void Function(PointerEvent event)? pointerDispatcher;

  void registerAll(ServiceExtensionRegistrar registrar) {
    registrar
      ..register(DesignerMethods.handshake, _handshake)
      ..register(DesignerMethods.ping, _ping)
      ..register(DesignerMethods.setProjectRoots, _setProjectRoots)
      ..register(DesignerMethods.setMode, _setMode)
      ..register(DesignerMethods.getState, (_) => _state())
      ..register(DesignerMethods.getTree, _getTree)
      ..register(DesignerMethods.getNode, _getNode)
      ..register(DesignerMethods.select, _select)
      ..register(DesignerMethods.selectRelative, _selectRelative)
      ..register(DesignerMethods.clearSelection, _clearSelection)
      ..register(DesignerMethods.highlight, _highlight)
      ..register(DesignerMethods.beginPlacement, _beginPlacement)
      ..register(DesignerMethods.cancelPlacement, _cancelPlacement)
      ..register(DesignerMethods.simulatePointer, _simulatePointer)
      ..register(DesignerMethods.screenshot, _screenshot)
      ..register(DesignerMethods.renderPreview, _renderPreview)
      ..register(DesignerMethods.setViewport, _setViewport)
      ..register(DesignerMethods.getTheme, (_) => <String, Object?>{'theme': controller.themeSnapshot()})
      ..register(DesignerMethods.setInspectorSync, (Map<String, String> p) {
        controller.announceToInspector = p['announce'] == 'true';
        return <String, Object?>{'announce': controller.announceToInspector};
      });
  }

  Map<String, Object?> _handshake(Map<String, String> params) {
    final String? clientVersion = params['protocolVersion'];
    if (clientVersion != null) {
      final int? clientMajor = int.tryParse(clientVersion.split('.').first);
      if (clientMajor != DesignerProtocol.major) {
        throw DesignerProtocolException(
          'incompatibleProtocol',
          'IDE speaks protocol $clientVersion but this runtime speaks ${DesignerProtocol.version}. '
              'Update the extension or the flutter_designer_runtime package.',
        );
      }
    }
    final List<String>? roots = _decodeList(params['projectRoots']);
    if (roots != null && roots.isNotEmpty) scope.setRoots(roots);
    controller.markConnected();
    return <String, Object?>{
      'protocolVersion': DesignerProtocol.version,
      'runtimeVersion': DesignerProtocol.runtimeVersion,
      'flutterVersion': FlutterVersion.version,
      'dartVersion': FlutterVersion.dartVersion ?? Platform.version.split(' ').first,
      'platform': defaultTargetPlatform.name,
      'capabilities': DesignerCapabilities.all,
      'projectRoots': scope.roots,
      ..._state(),
    };
  }

  Map<String, Object?> _ping(Map<String, String> params) {
    controller.markConnected();
    return <String, Object?>{'mode': controller.mode.name};
  }

  Map<String, Object?> _setProjectRoots(Map<String, String> params) {
    scope.setRoots(_decodeList(params['roots']) ?? const <String>[]);
    return <String, Object?>{'projectRoots': scope.roots};
  }

  Map<String, Object?> _setMode(Map<String, String> params) {
    controller.setMode(DesignerMode.parse(params['mode']));
    return _state();
  }

  Map<String, Object?> _state() {
    final Element? selected = controller.selected;
    return <String, Object?>{
      'mode': controller.mode.name,
      'selection': selected == null ? null : controller.describe(selected),
      'placement': controller.placement?.token,
      'viewport': controller.viewport.value?.toJson(),
      'session': <String, Object?>{
        'kind': controller.component == null ? 'application' : 'component',
        'component': ?controller.component,
        if (controller.component != null) 'context': controller.applicationContext ? 'application' : 'isolated',
      },
    };
  }

  Map<String, Object?> _getTree(Map<String, String> params) {
    final Element? root = controller.appRoot;
    if (root == null) {
      return <String, Object?>{'roots': const <Object?>[], 'nodeCount': 0, 'fingerprint': 0};
    }
    return controller.tree.snapshot(root).toJson();
  }

  Element _requireNode(Map<String, String> params) {
    final Element? element = _resolveNode(params);
    if (element == null) throw DesignerProtocolException('nodeNotFound', 'No live design node for $params');
    return element;
  }

  Element? _resolveNode(Map<String, String> params) {
    final Element? byId = controller.tree.registry.elementOf(params['id']);
    if (byId != null) return byId;
    final String? file = params['file'];
    final int? line = int.tryParse(params['line'] ?? '');
    final int? column = int.tryParse(params['column'] ?? '');
    final Element? root = controller.appRoot;
    if (file == null || line == null || column == null || root == null) return null;
    return controller.tree.findByLocation(
      root,
      SourceLocation(file: file, line: line, column: column),
      occurrence: int.tryParse(params['occurrence'] ?? '') ?? 0,
    );
  }

  Map<String, Object?> _getNode(Map<String, String> params) => controller.describe(_requireNode(params));

  Map<String, Object?> _select(Map<String, String> params) {
    final Element? element = _resolveNode(params);
    controller.select(element, SelectionReason.ide, additive: params['additive'] == 'true');
    final Element? selected = controller.selected;
    return <String, Object?>{'node': selected == null ? null : controller.describe(selected)};
  }

  Map<String, Object?> _selectRelative(Map<String, String> params) {
    final Element? target = controller.relative(params['direction'] ?? 'parent');
    if (target != null) controller.select(target, SelectionReason.ide);
    final Element? selected = controller.selected;
    return <String, Object?>{'node': selected == null ? null : controller.describe(selected)};
  }

  Map<String, Object?> _clearSelection(Map<String, String> params) {
    controller.select(null, SelectionReason.ide);
    return const <String, Object?>{'node': null};
  }

  Map<String, Object?> _highlight(Map<String, String> params) {
    controller.highlight(_resolveNode(params));
    return <String, Object?>{'highlighted': controller.highlighted != null};
  }

  Map<String, Object?> _beginPlacement(Map<String, String> params) {
    final String? token = params['token'];
    if (token == null || token.isEmpty) throw DesignerProtocolException('invalidParams', 'token is required');
    controller.beginPlacement(PlacementRequest(token: token, label: params['label'] ?? token));
    return _state();
  }

  Map<String, Object?> _cancelPlacement(Map<String, String> params) {
    controller.cancelPlacement();
    return _state();
  }

  Future<Map<String, Object?>> _screenshot(Map<String, String> params) async {
    final Element element = _requireNode(params);
    final Map<String, Object?>? shot = await controller.screenshot(
      element,
      maxSize: double.tryParse(params['maxSize'] ?? '') ?? 320,
    );
    return shot ?? const <String, Object?>{'png': null};
  }

  /// `setViewport {width?, height?, devicePixelRatio?, textScale?, brightness?}`
  /// — no parameters restores the real window.
  Future<Map<String, Object?>> _setViewport(Map<String, String> params) async {
    controller.setViewport(ViewportConfig.fromParams(params));
    await SchedulerBinding.instance.endOfFrame;
    return _state();
  }

  Future<Map<String, Object?>> _renderPreview(Map<String, String> params) async {
    final String? id = params['id'];
    if (id == null) throw DesignerProtocolException('invalidParams', 'id is required');
    final Map<String, Object?>? shot = await controller.renderPreview(
      id,
      maxSize: double.tryParse(params['maxSize'] ?? '') ?? 240,
    );
    return shot ?? <String, Object?>{'png': null, 'available': controller.previews.factories.containsKey(id)};
  }

  int _syntheticPointer = 0x5D000;

  /// Dispatches synthetic pointer events through the real gesture pipeline,
  /// so automation exercises exactly the code paths a user's click does.
  Future<Map<String, Object?>> _simulatePointer(Map<String, String> params) async {
    final void Function(PointerEvent event)? dispatch = pointerDispatcher;
    if (dispatch == null) throw DesignerProtocolException('unsupported', 'No pointer dispatcher');
    final double? x = double.tryParse(params['x'] ?? '');
    final double? y = double.tryParse(params['y'] ?? '');
    if (x == null || y == null) throw DesignerProtocolException('invalidParams', 'x and y are required');
    final Offset position = Offset(x, y);
    final String kind = params['kind'] ?? 'tap';
    final int pointer = ++_syntheticPointer;
    switch (kind) {
      case 'tap':
        dispatch(PointerAddedEvent(pointer: pointer, position: position));
        dispatch(PointerDownEvent(pointer: pointer, position: position, buttons: kPrimaryButton));
        dispatch(PointerUpEvent(pointer: pointer, position: position));
        dispatch(PointerRemovedEvent(pointer: pointer, position: position));
      case 'hover':
        dispatch(PointerAddedEvent(pointer: pointer, position: position, kind: PointerDeviceKind.mouse, device: 0x5D));
        dispatch(PointerHoverEvent(pointer: pointer, position: position, kind: PointerDeviceKind.mouse, device: 0x5D));
      case 'drag':
        final double? toX = double.tryParse(params['toX'] ?? '');
        final double? toY = double.tryParse(params['toY'] ?? '');
        if (toX == null || toY == null) throw DesignerProtocolException('invalidParams', 'toX/toY required');
        final Offset end = Offset(toX, toY);
        dispatch(PointerAddedEvent(pointer: pointer, position: position));
        dispatch(PointerDownEvent(pointer: pointer, position: position, buttons: kPrimaryButton));
        const double steps = 8;
        for (int i = 1; i <= steps; i++) {
          final Offset at = Offset.lerp(position, end, i / steps)!;
          dispatch(PointerMoveEvent(pointer: pointer, position: at, delta: (end - position) / steps, buttons: kPrimaryButton));
        }
        dispatch(PointerUpEvent(pointer: pointer, position: end));
        dispatch(PointerRemovedEvent(pointer: pointer, position: end));
      default:
        throw DesignerProtocolException('invalidParams', 'Unknown pointer kind $kind');
    }
    // Let timers (hover coalescing) and the next frame settle.
    await Future<void>.delayed(const Duration(milliseconds: 16));
    await SchedulerBinding.instance.endOfFrame;
    return _state();
  }

  static List<String>? _decodeList(String? json) {
    if (json == null || json.isEmpty) return null;
    final Object? decoded = jsonDecode(json);
    if (decoded is! List) throw DesignerProtocolException('invalidParams', 'Expected a JSON list');
    return decoded.map((Object? e) => '$e').toList();
  }
}
