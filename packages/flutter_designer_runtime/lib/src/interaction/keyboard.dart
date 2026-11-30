import 'package:flutter/services.dart';

import '../protocol.dart';

/// Commands the keyboard can trigger in design mode.
enum DesignerKeyCommand {
  escape,
  selectParent,
  selectFirstChild,
  selectNextSibling,
  selectPreviousSibling,

  /// Maps to a [DesignerAction] sent to the IDE (see [DesignerKeymap.actionFor]).
  action,
}

/// Keyboard bindings of the design surface, separated from the controller so
/// they can be customized or replaced without touching interaction logic.
///
/// Defaults:
///  * Delete/Backspace: delete · Ctrl+D: duplicate · Ctrl+Z / Ctrl+Shift+Z /
///    Ctrl+Y: undo/redo · Enter / double-click: edit primary property ·
///    F12: open source · Ctrl+↑/↓: move widget · Ctrl+C/X/V: copy/cut/paste.
///  * Esc: cancel placement or select parent · ←: parent · →: first child ·
///    ↑/↓: previous/next sibling.
class DesignerKeymap {
  const DesignerKeymap();

  DesignerKeyCommand? resolve(KeyEvent event, HardwareKeyboard keyboard) {
    if (actionFor(event, keyboard) != null) return DesignerKeyCommand.action;
    final LogicalKeyboardKey key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) return DesignerKeyCommand.escape;
    if (key == LogicalKeyboardKey.arrowLeft) return DesignerKeyCommand.selectParent;
    if (key == LogicalKeyboardKey.arrowRight) return DesignerKeyCommand.selectFirstChild;
    if (key == LogicalKeyboardKey.arrowDown) return DesignerKeyCommand.selectNextSibling;
    if (key == LogicalKeyboardKey.arrowUp) return DesignerKeyCommand.selectPreviousSibling;
    return null;
  }

  DesignerAction? actionFor(KeyEvent event, HardwareKeyboard keyboard) {
    final LogicalKeyboardKey key = event.logicalKey;
    final bool primary = keyboard.isControlPressed || keyboard.isMetaPressed;
    final bool shift = keyboard.isShiftPressed;
    if (key == LogicalKeyboardKey.delete || key == LogicalKeyboardKey.backspace) return DesignerAction.delete;
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) return DesignerAction.primaryEdit;
    if (key == LogicalKeyboardKey.f12) return DesignerAction.openSource;
    if (!primary) return null;
    if (key == LogicalKeyboardKey.keyD) return DesignerAction.duplicate;
    if (key == LogicalKeyboardKey.keyC) return DesignerAction.copy;
    if (key == LogicalKeyboardKey.keyX) return DesignerAction.cut;
    if (key == LogicalKeyboardKey.keyV) return DesignerAction.paste;
    if (key == LogicalKeyboardKey.keyZ) return shift ? DesignerAction.redo : DesignerAction.undo;
    if (key == LogicalKeyboardKey.keyY) return DesignerAction.redo;
    if (key == LogicalKeyboardKey.arrowUp) return DesignerAction.moveUp;
    if (key == LogicalKeyboardKey.arrowDown) return DesignerAction.moveDown;
    return null;
  }
}
