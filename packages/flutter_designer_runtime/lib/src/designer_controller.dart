import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'interaction/drop_target.dart';
import 'interaction/geometry.dart';
import 'interaction/hit_tester.dart';
import 'interaction/keyboard.dart';
import 'protocol.dart';
import 'service/event_sink.dart';
import 'tree/design_tree.dart';
import 'tree/source_location.dart';

/// A pending "place a new widget" request started from the IDE palette.
@immutable
class PlacementRequest {
  const PlacementRequest({required this.token, required this.label});

  /// Opaque token echoed back in `dropRequested`, so the IDE knows which
  /// palette entry/template to insert.
  final String token;

  /// Text shown next to the cursor, e.g. `TextField`.
  final String label;
}

class _PointerDown {
  _PointerDown(this.pointer, this.position, this.node);

  final int pointer;
  final Offset position;
  final Element? node;
}

/// State and interaction rules of the design surface.
///
/// Owns: mode, selection, hover, IDE highlight, placement and drag-move.
/// Delegates structure queries to [DesignTree], geometry to [DesignHitTester]
/// / [DropTargetResolver] and outbound messages to [DesignerEventSink].
/// It never edits code: structural intents are *requested* from the IDE.
class DesignerController extends ChangeNotifier {
  DesignerController({
    required this.tree,
    required this.events,
    this.hitTester = const DesignHitTester(),
    this.dropResolver = const DropTargetResolver(),
    this.keymap = const DesignerKeymap(),
    this.leaseTimeout = const Duration(seconds: 45),
    this.treeCheckInterval = const Duration(milliseconds: 400),
  });

  final DesignTree tree;
  final DesignerEventSink events;
  final DesignHitTester hitTester;
  final DropTargetResolver dropResolver;
  final DesignerKeymap keymap;

  /// Design mode automatically reverts to run mode when the IDE stops pinging
  /// for this long (IDE crashed / disconnected), so the app never stays stuck.
  final Duration leaseTimeout;
  final Duration treeCheckInterval;

  /// Key of the subtree holding the user's app (excludes designer chrome).
  final GlobalKey appKey = GlobalKey(debugLabel: 'flutter_designer.app');

  DesignerMode _mode = DesignerMode.run;
  Element? _selected;
  Element? _hovered;
  Element? _highlighted;
  PlacementRequest? _placement;
  DropTarget? _dropTarget;
  Offset? _pointerPosition;
  _PointerDown? _down;
  Element? _dragging;
  Rect? _dragStartRect;
  DateTime? _lastTapTime;
  Offset? _lastTapPosition;
  bool _connected = false;
  DateTime _lastPing = DateTime.now();
  Timer? _leaseTimer;
  Timer? _hoverTimer;
  Offset? _pendingHover;
  int? _lastFingerprint;
  Duration? _lastTreeCheck;
  bool _frameCallbackInstalled = false;
  bool _keyboardInstalled = false;
  bool _disposed = false;

  DesignerMode get mode => _mode;
  bool get capturesInput => _mode == DesignerMode.design;
  Element? get selected => _selected?.mounted == true ? _selected : null;
  Element? get hovered => _hovered?.mounted == true ? _hovered : null;
  Element? get highlighted => _highlighted?.mounted == true ? _highlighted : null;
  PlacementRequest? get placement => _placement;
  DropTarget? get dropTarget => _dropTarget;
  Element? get dragging => _dragging;
  Offset? get pointerPosition => _pointerPosition;
  bool get isConnected => _connected;

  Element? get appRoot => appKey.currentContext as Element?;
  RenderObject? get appRenderObject => appRoot?.findRenderObject();

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  /// Installs the per-frame hook (tree change detection, overlay tracking).
  void attachToScheduler(SchedulerBinding scheduler) {
    if (_frameCallbackInstalled) return;
    _frameCallbackInstalled = true;
    scheduler.addPersistentFrameCallback(_afterFrame);
  }

  /// Called on every handshake/ping from the IDE.
  void markConnected() {
    _connected = true;
    _lastPing = DateTime.now();
    if (_mode == DesignerMode.design && _leaseTimer == null) _startLease();
  }

  void handleReassemble() {
    _lastFingerprint = null;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      events.post(DesignerEvents.reassembled, <String, Object?>{'selection': _nodeRef(selected)});
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _leaseTimer?.cancel();
    _hoverTimer?.cancel();
    _uninstallKeyboard();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Mode
  // ---------------------------------------------------------------------------

  void setMode(DesignerMode mode, {String reason = 'ide'}) {
    if (_mode == mode) return;
    _mode = mode;
    if (mode == DesignerMode.design) {
      // Focused text fields would otherwise keep receiving platform text input.
      FocusManager.instance.primaryFocus?.unfocus();
      _installKeyboard();
      if (_connected) _startLease();
    } else {
      _uninstallKeyboard();
      _leaseTimer?.cancel();
      _leaseTimer = null;
      _hovered = null;
      _placement = null;
      _dropTarget = null;
      _dragging = null;
      _down = null;
    }
    events.post(DesignerEvents.modeChanged, <String, Object?>{'mode': mode.name, 'reason': reason});
    notifyListeners();
  }

  void _startLease() {
    _lastPing = DateTime.now();
    _leaseTimer?.cancel();
    _leaseTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_connected && DateTime.now().difference(_lastPing) > leaseTimeout) {
        setMode(DesignerMode.run, reason: 'leaseExpired');
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Selection
  // ---------------------------------------------------------------------------

  void select(Element? element, SelectionReason reason) {
    final Element? node = element == null ? null : tree.designNodeAtOrAbove(element);
    if (node == _selected && node != null) return;
    _selected = node;
    if (node != null && reason == SelectionReason.ide) _ensureVisible(node);
    events.post(DesignerEvents.selectionChanged, <String, Object?>{
      'reason': reason.name,
      'node': node == null ? null : describe(node),
    });
    notifyListeners();
  }

  /// Selects by source location (used after hot reload / from the editor).
  Element? selectByLocation(SourceLocation location, {int occurrence = 0, required SelectionReason reason}) {
    final Element? root = appRoot;
    if (root == null) return null;
    final Element? element = tree.findByLocation(root, location, occurrence: occurrence);
    if (element != null) select(element, reason);
    return element;
  }

  Element? relative(String direction, {Element? from}) {
    final Element? origin = from ?? selected;
    if (origin == null) return null;
    switch (direction) {
      case 'parent':
        return tree.designParentOf(origin);
      case 'firstChild':
        final List<Element> children = tree.designChildrenOf(origin);
        return children.isEmpty ? null : children.first;
      case 'nextSibling':
      case 'previousSibling':
        final Element? parent = tree.designParentOf(origin);
        if (parent == null) return null;
        final List<Element> siblings = tree.designChildrenOf(parent);
        final int index = siblings.indexOf(origin) + (direction == 'nextSibling' ? 1 : -1);
        return index >= 0 && index < siblings.length ? siblings[index] : null;
    }
    throw ArgumentError.value(direction, 'direction');
  }

  void highlight(Element? element) {
    if (_highlighted == element) return;
    _highlighted = element;
    notifyListeners();
  }

  void _ensureVisible(Element element) {
    try {
      Scrollable.ensureVisible(element, duration: const Duration(milliseconds: 200), alignment: 0.5);
    } on Object {
      // Not inside a scrollable / not laid out: nothing to do.
    }
  }

  // ---------------------------------------------------------------------------
  // Placement (palette -> app)
  // ---------------------------------------------------------------------------

  void beginPlacement(PlacementRequest request) {
    if (_mode != DesignerMode.design) setMode(DesignerMode.design);
    _placement = request;
    _dropTarget = null;
    notifyListeners();
  }

  void cancelPlacement() {
    if (_placement == null && _dragging == null) return;
    _placement = null;
    _dragging = null;
    _dropTarget = null;
    _down = null;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Pointer input (from the design input layer)
  // ---------------------------------------------------------------------------

  void handlePointerEvent(PointerEvent event) {
    if (!capturesInput) return;
    _pointerPosition = event.position;
    switch (event) {
      case PointerHoverEvent():
        _scheduleHover(event.position);
      case PointerDownEvent():
        _onDown(event);
      case PointerMoveEvent():
        _onMove(event);
      case PointerUpEvent():
        _onUp(event);
      case PointerCancelEvent():
        _down = null;
        _dragging = null;
        _dropTarget = null;
        notifyListeners();
      case PointerRemovedEvent():
        _hovered = null;
        _pointerPosition = null;
        notifyListeners();
      default:
        break;
    }
  }

  Element? nodeAt(Offset globalPosition) {
    final RenderObject? root = appRenderObject;
    if (root == null) return null;
    return hitTester.designNodeAt(globalPosition, root, tree);
  }

  void _scheduleHover(Offset position) {
    // Coalesce bursts of hover events into one hit test per event-loop turn.
    _pendingHover = position;
    _hoverTimer ??= Timer(Duration.zero, () {
      _hoverTimer = null;
      final Offset? pending = _pendingHover;
      if (pending == null || !capturesInput) return;
      _updateHover(pending);
    });
  }

  void _updateHover(Offset position) {
    final RenderObject? root = appRenderObject;
    if (root == null) return;
    _hovered = nodeAt(position);
    if (_placement != null) {
      _dropTarget = dropResolver.resolve(position, root, tree);
    }
    notifyListeners();
  }

  void _onDown(PointerDownEvent event) {
    if (event.buttons & kSecondaryButton != 0) return;
    _down = _PointerDown(event.pointer, event.position, nodeAt(event.position));
  }

  void _onMove(PointerMoveEvent event) {
    final _PointerDown? down = _down;
    final RenderObject? root = appRenderObject;
    if (down == null || root == null || down.pointer != event.pointer) return;
    final double slop = event.kind == PointerDeviceKind.mouse ? kPrecisePointerHitSlop * 2 : kTouchSlop;
    if (_dragging == null && _placement == null) {
      if ((event.position - down.position).distance < slop || down.node == null) return;
      _dragging = down.node;
      _dragStartRect = ElementGeometry.globalRectOf(down.node!);
      if (_selected != down.node) select(down.node, SelectionReason.pointer);
    }
    _dropTarget = dropResolver.resolve(event.position, root, tree, exclude: _dragging);
    notifyListeners();
  }

  void _onUp(PointerUpEvent event) {
    final _PointerDown? down = _down;
    _down = null;
    if (down == null || down.pointer != event.pointer) return;

    final Element? dragged = _dragging;
    if (dragged != null) {
      final DropTarget? target = _dropTarget;
      _dragging = null;
      _dropTarget = null;
      if (target != null && target.position != null) {
        _postStackMove(dragged, target, event.position - down.position);
      } else if (target != null && !_isNoOpMove(dragged, target)) {
        events.post(DesignerEvents.moveRequested, <String, Object?>{
          'node': _nodeRef(dragged),
          'target': _targetJson(target),
        });
      }
      notifyListeners();
      return;
    }

    final PlacementRequest? placement = _placement;
    if (placement != null) {
      final RenderObject? root = appRenderObject;
      final DropTarget? target = root == null ? null : dropResolver.resolve(event.position, root, tree);
      _placement = null;
      _dropTarget = null;
      if (target != null) {
        events.post(DesignerEvents.dropRequested, <String, Object?>{
          'token': placement.token,
          'label': placement.label,
          'target': _targetJson(target),
        });
      }
      notifyListeners();
      return;
    }

    final DateTime now = DateTime.now();
    final bool isDoubleTap = _lastTapTime != null &&
        now.difference(_lastTapTime!) < kDoubleTapTimeout &&
        (_lastTapPosition! - event.position).distance < kDoubleTapSlop;
    _lastTapTime = isDoubleTap ? null : now;
    _lastTapPosition = event.position;

    select(down.node, SelectionReason.pointer);
    if (isDoubleTap && down.node != null) requestAction(DesignerAction.primaryEdit);
  }

  /// Moves inside a Stack translate into new `left/top` (absolute
  /// coordinates only exist in Stack). The moved node is the Stack's direct
  /// design child containing what was grabbed (e.g. the Positioned around a
  /// grabbed Text).
  void _postStackMove(Element dragged, DropTarget target, Offset delta) {
    final Rect? stackRect = ElementGeometry.globalRectOf(target.parent);
    Element? direct;
    for (final Element child in tree.designChildrenOf(target.parent)) {
      if (child == dragged || _isAncestor(child, dragged)) direct = child;
    }
    final Element moved = direct ?? dragged;
    final Rect? start = direct == null ? null : (direct == dragged ? _dragStartRect : ElementGeometry.globalRectOf(direct));
    final Offset position = start != null && stackRect != null
        ? start.topLeft + delta - stackRect.topLeft
        : target.position!;
    events.post(DesignerEvents.moveRequested, <String, Object?>{
      'node': _nodeRef(moved),
      'target': <String, Object?>{..._targetJson(target), 'position': <String, double>{'x': position.dx, 'y': position.dy}},
      'withinStack': direct != null,
    });
  }

  static bool _isAncestor(Element ancestor, Element node) {
    bool found = false;
    node.visitAncestorElements((Element e) {
      if (e == ancestor) found = true;
      return !found;
    });
    return found;
  }

  bool _isNoOpMove(Element node, DropTarget target) {
    if (target.kind != DropKind.list) return false;
    final Element? parent = tree.designParentOf(node);
    if (parent != target.parent) return false;
    final List<Element> siblings = tree.designChildrenOf(parent!);
    final int index = siblings.indexOf(node);
    final Element? previous = index > 0 ? siblings[index - 1] : null;
    final Element? next = index + 1 < siblings.length ? siblings[index + 1] : null;
    return target.after == previous && target.before == next;
  }

  // ---------------------------------------------------------------------------
  // Keyboard
  // ---------------------------------------------------------------------------

  void _installKeyboard() {
    if (_keyboardInstalled) return;
    _keyboardInstalled = true;
    HardwareKeyboard.instance.addHandler(_handleKey);
  }

  void _uninstallKeyboard() {
    if (!_keyboardInstalled) return;
    _keyboardInstalled = false;
    HardwareKeyboard.instance.removeHandler(_handleKey);
  }

  bool _handleKey(KeyEvent event) {
    if (!capturesInput) return false;
    if (event is KeyUpEvent) return true;
    final DesignerKeyCommand? command = keymap.resolve(event, HardwareKeyboard.instance);
    switch (command) {
      case null:
        break;
      case DesignerKeyCommand.escape:
        if (_placement != null || _dragging != null) {
          cancelPlacement();
        } else {
          _selectRelative('parent');
        }
      case DesignerKeyCommand.selectParent:
        _selectRelative('parent');
      case DesignerKeyCommand.selectFirstChild:
        _selectRelative('firstChild');
      case DesignerKeyCommand.selectNextSibling:
        _selectRelative('nextSibling');
      case DesignerKeyCommand.selectPreviousSibling:
        _selectRelative('previousSibling');
      case DesignerKeyCommand.action:
        final DesignerAction? action = keymap.actionFor(event, HardwareKeyboard.instance);
        if (action != null) requestAction(action);
    }
    // Design mode swallows every key so the app does not react to typing.
    return true;
  }

  void _selectRelative(String direction) {
    final Element? target = relative(direction);
    if (target != null) select(target, SelectionReason.keyboard);
  }

  void requestAction(DesignerAction action) {
    events.post(DesignerEvents.actionRequested, <String, Object?>{
      'action': action.name,
      'node': _nodeRef(selected),
    });
  }

  // ---------------------------------------------------------------------------
  // Frame hook: tree change detection + overlay tracking
  // ---------------------------------------------------------------------------

  void _afterFrame(Duration timeStamp) {
    // Persistent frame callbacks cannot be unregistered.
    if (_disposed) return;
    if (_connected) {
      final Duration? last = _lastTreeCheck;
      if (last == null || timeStamp - last >= treeCheckInterval || timeStamp < last) {
        _lastTreeCheck = timeStamp;
        final Element? root = appRoot;
        if (root != null) {
          final int fingerprint = tree.snapshot(root).fingerprint;
          if (_lastFingerprint != null && fingerprint != _lastFingerprint) {
            events.post(DesignerEvents.treeChanged, <String, Object?>{'fingerprint': fingerprint});
          }
          _lastFingerprint = fingerprint;
        }
      }
    }
    if (capturesInput && (_selected != null || _hovered != null || _highlighted != null)) {
      final int signature = _overlaySignature();
      if (signature != _lastOverlaySignature) {
        _lastOverlaySignature = signature;
        // Geometry moved (animation, scroll, relayout): repaint the overlay.
        notifyListeners();
      }
    }
  }

  int? _lastOverlaySignature;

  int _overlaySignature() {
    Rect? rectOf(Element? element) => element == null ? null : ElementGeometry.globalRectOf(element);
    return Object.hash(rectOf(selected), rectOf(hovered), rectOf(highlighted));
  }

  // ---------------------------------------------------------------------------
  // Serialization
  // ---------------------------------------------------------------------------

  /// Full description of [element] (selection payload / `getNode`).
  Map<String, Object?> describe(Element element) {
    final Element? root = appRoot;
    final DesignTreeSnapshot? snapshot = root == null ? null : tree.snapshot(root);
    final Map<String, Object?> json = tree.describe(element, tree: snapshot);
    final Rect? rect = ElementGeometry.globalRectOf(element);
    if (rect != null) json['rect'] = <double>[rect.left, rect.top, rect.width, rect.height];
    return json;
  }

  Map<String, Object?>? _nodeRef(Element? element) {
    if (element == null || !element.mounted) return null;
    final Element? root = appRoot;
    final DesignTreeSnapshot? snapshot = root == null ? null : tree.snapshot(root);
    final DesignNodeSnapshot? node = snapshot?.byElement[element];
    return <String, Object?>{
      'id': tree.registry.idOf(element),
      'type': DesignTree.describeType(element.widget),
      'location': tree.locationOf(element)?.toJson(),
      'occurrence': node?.occurrence ?? 0,
    };
  }

  Map<String, Object?> _targetJson(DropTarget target) => <String, Object?>{
    'kind': target.kind.name,
    'parent': _nodeRef(target.parent),
    'before': _nodeRef(target.before),
    'after': _nodeRef(target.after),
    'axis': target.axis?.name,
    if (target.position != null) 'position': <String, double>{'x': target.position!.dx, 'y': target.position!.dy},
  };

  // ---------------------------------------------------------------------------
  // Screenshot (live preview of the selection, rendered by Flutter itself)
  // ---------------------------------------------------------------------------

  /// PNG of [element] as currently painted, at most [maxSize] logical pixels
  /// on its longest side (debug builds only: uses layer debug access).
  Future<Map<String, Object?>?> screenshot(Element element, {double maxSize = 320}) async {
    final RenderObject? renderObject = element.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize || !renderObject.attached) return null;
    RenderObject? boundary = renderObject;
    while (boundary != null && !boundary.isRepaintBoundary) {
      boundary = boundary.parent;
    }
    final ContainerLayer? layer = boundary?.debugLayer;
    if (boundary == null || layer is! OffsetLayer) return null;
    final Rect local = MatrixUtils.transformRect(renderObject.getTransformTo(boundary), Offset.zero & renderObject.size);
    if (local.isEmpty) return null;
    final double longest = local.width > local.height ? local.width : local.height;
    final double ratio = (maxSize / longest).clamp(0.05, 2.0);
    final ui.Image image = await layer.toImage(local, pixelRatio: ratio);
    try {
      final ByteData? data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) return null;
      return <String, Object?>{
        'png': base64Encode(data.buffer.asUint8List()),
        'width': image.width,
        'height': image.height,
        'logicalSize': <double>[local.width, local.height],
      };
    } finally {
      image.dispose();
    }
  }
}
