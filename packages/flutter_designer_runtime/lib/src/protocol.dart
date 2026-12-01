/// Flutter Designer runtime protocol (version 1).
///
/// The protocol travels over the Dart VM Service of a debug app:
///  * IDE -> runtime: VM service extensions `ext.flutter_designer.<method>`.
///  * runtime -> IDE: `developer.postEvent('flutter_designer.<event>', data)`
///    on the `Extension` stream.
///
/// Riding on the VM Service means the designer opens no socket of its own and
/// inherits the VM Service's loopback binding and secret auth code.
///
/// Keep in sync with `packages/vscode_extension/src/core/runtime/protocol.ts`
/// and `docs/protocol.md`.
library;

/// Protocol constants.
abstract final class DesignerProtocol {
  /// Semantic version of the wire protocol. Major bumps are breaking.
  static const String version = '1.0.0';

  /// Major component of [version]; peers with different majors must refuse.
  static const int major = 1;

  /// Version of this runtime package.
  static const String runtimeVersion = '0.3.0';

  /// Prefix of every service extension registered by the runtime.
  static const String extensionPrefix = 'ext.flutter_designer.';

  /// Prefix of every event kind posted by the runtime.
  static const String eventPrefix = 'flutter_designer.';
}

/// Service extension method names (without [DesignerProtocol.extensionPrefix]).
abstract final class DesignerMethods {
  static const String handshake = 'handshake';
  static const String ping = 'ping';
  static const String setProjectRoots = 'setProjectRoots';
  static const String setMode = 'setMode';
  static const String getState = 'getState';
  static const String getTree = 'getTree';
  static const String getNode = 'getNode';
  static const String select = 'select';
  static const String selectRelative = 'selectRelative';
  static const String clearSelection = 'clearSelection';
  static const String highlight = 'highlight';
  static const String beginPlacement = 'beginPlacement';
  static const String cancelPlacement = 'cancelPlacement';
  static const String simulatePointer = 'simulatePointer';
  static const String screenshot = 'screenshot';
  static const String renderPreview = 'renderPreview';
  static const String setViewport = 'setViewport';
  static const String getTheme = 'getTheme';
  static const String setInspectorSync = 'setInspectorSync';

  static const List<String> all = <String>[
    handshake,
    ping,
    setProjectRoots,
    setMode,
    getState,
    getTree,
    getNode,
    select,
    selectRelative,
    clearSelection,
    highlight,
    beginPlacement,
    cancelPlacement,
    simulatePointer,
    screenshot,
    renderPreview,
    setViewport,
    getTheme,
    setInspectorSync,
  ];
}

/// Event kinds (without [DesignerProtocol.eventPrefix]).
abstract final class DesignerEvents {
  static const String ready = 'ready';
  static const String modeChanged = 'modeChanged';
  static const String selectionChanged = 'selectionChanged';
  static const String treeChanged = 'treeChanged';
  static const String dropRequested = 'dropRequested';
  static const String moveRequested = 'moveRequested';
  static const String actionRequested = 'actionRequested';
  static const String reassembled = 'reassembled';

  /// A previewed component threw while building (Component Session).
  static const String componentError = 'componentError';
}

/// Interaction mode of the running app.
enum DesignerMode {
  /// The app behaves exactly as a normal Flutter app.
  run,

  /// Pointer and keyboard input is captured by the designer.
  design;

  static DesignerMode parse(String? value) => DesignerMode.values.firstWhere(
    (DesignerMode m) => m.name == value,
    orElse: () => throw ArgumentError.value(value, 'mode', 'Unknown mode'),
  );
}

/// Why a selection changed. Lets the IDE avoid feedback loops.
/// `inspector`: the Flutter Inspector (DevTools, IDE plugins) selected it.
enum SelectionReason { pointer, keyboard, ide, reload, inspector }

/// Structural actions requested from inside the app (keyboard shortcuts,
/// double click). The IDE owns the code, so it performs them.
enum DesignerAction {
  delete,
  duplicate,
  undo,
  redo,
  openSource,
  primaryEdit,
  moveUp,
  moveDown,
  toggleMode,
  copy,
  cut,
  paste,
}

/// Capabilities advertised in the handshake, so newer IDEs can feature-detect.
abstract final class DesignerCapabilities {
  static const String selection = 'selection';
  static const String hover = 'hover';
  static const String tree = 'tree';
  static const String placement = 'placement';
  static const String dragMove = 'dragMove';
  static const String keyboard = 'keyboard';
  static const String simulatePointer = 'simulatePointer';
  static const String screenshot = 'screenshot';
  static const String stackPositioning = 'stackPositioning';
  static const String palettePreviews = 'palettePreviews';
  static const String viewport = 'viewport';
  static const String inspectorSync = 'inspectorSync';

  static const List<String> all = <String>[
    selection,
    hover,
    tree,
    placement,
    dragMove,
    keyboard,
    simulatePointer,
    screenshot,
    stackPositioning,
    palettePreviews,
    viewport,
    inspectorSync,
  ];
}
