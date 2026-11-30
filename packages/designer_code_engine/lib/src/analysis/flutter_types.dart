import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/nullability_suffix.dart';
import 'package:analyzer/dart/element/type.dart';

/// Identity of a Dart class by declaring library + name. Comparing by
/// declaring library (not by import path) is stable across the Material /
/// Cupertino package split (`material_ui`, `cupertino_ui`).
class ClassRef {
  const ClassRef(this.library, this.name) : alsoIn = const <String>[];

  /// A class declared anywhere in [package] (for packages whose internal
  /// library layout changes between versions, e.g. riverpod, bloc).
  const ClassRef.inPackage(String package, this.name) : library = 'package:$package/', alsoIn = const <String>[];

  /// A class that moved between libraries across SDK versions (Flutter 3.50
  /// moved `ChangeNotifier` & co. to `package:listen`). A location ending in
  /// `/` matches a whole package.
  const ClassRef.movable(this.library, this.name, {required this.alsoIn});

  final String library;
  final String name;
  final List<String> alsoIn;

  bool matches(InterfaceElement element) {
    if (element.name != name) return false;
    final String uri = element.library.uri.toString();
    bool at(String location) => location.endsWith('/') ? uri.startsWith(location) : uri == location;
    return at(library) || alsoIn.any(at);
  }
}

/// Semantic predicates over Flutter framework types.
abstract final class FlutterTypes {
  static const ClassRef widget = ClassRef('package:flutter/src/widgets/framework.dart', 'Widget');
  static const ClassRef preferredSizeWidget = ClassRef(
    'package:flutter/src/widgets/preferred_size.dart',
    'PreferredSizeWidget',
  );
  static const ClassRef color = ClassRef('dart:ui', 'Color');
  static const ClassRef edgeInsets = ClassRef('package:flutter/src/painting/edge_insets.dart', 'EdgeInsets');
  static const ClassRef edgeInsetsGeometry = ClassRef(
    'package:flutter/src/painting/edge_insets.dart',
    'EdgeInsetsGeometry',
  );
  static const ClassRef alignment = ClassRef('package:flutter/src/painting/alignment.dart', 'Alignment');
  static const ClassRef alignmentGeometry = ClassRef(
    'package:flutter/src/painting/alignment.dart',
    'AlignmentGeometry',
  );
  static const ClassRef iconData = ClassRef('package:flutter/src/widgets/icon_data.dart', 'IconData');
  static const ClassRef textStyle = ClassRef('package:flutter/src/painting/text_style.dart', 'TextStyle');
  static const ClassRef borderRadius = ClassRef('package:flutter/src/painting/border_radius.dart', 'BorderRadius');
  static const ClassRef borderRadiusGeometry = ClassRef(
    'package:flutter/src/painting/border_radius.dart',
    'BorderRadiusGeometry',
  );
  static const ClassRef duration = ClassRef('dart:core', 'Duration');
  static const ClassRef boxConstraints = ClassRef('package:flutter/src/rendering/box.dart', 'BoxConstraints');
  static const ClassRef key = ClassRef('package:flutter/src/foundation/key.dart', 'Key');
  static const ClassRef buildContext = ClassRef('package:flutter/src/widgets/framework.dart', 'BuildContext');
  static const ClassRef state = ClassRef('package:flutter/src/widgets/framework.dart', 'State');
  static const String _changeNotifierLibrary = 'package:flutter/src/foundation/change_notifier.dart';
  static const List<String> _listenPackage = <String>['package:listen/'];
  static const ClassRef changeNotifier = ClassRef.movable(_changeNotifierLibrary, 'ChangeNotifier', alsoIn: _listenPackage);
  static const ClassRef valueListenable = ClassRef.movable(_changeNotifierLibrary, 'ValueListenable', alsoIn: _listenPackage);
  static const ClassRef valueNotifier = ClassRef.movable(_changeNotifierLibrary, 'ValueNotifier', alsoIn: _listenPackage);

  /// The supertype of [type] that is [ref] (with its type arguments), or
  /// null. `asSupertype(CounterCubit, BlocBase)` → `BlocBase<int>`.
  static InterfaceType? asSupertype(DartType? type, ClassRef ref) {
    if (type is! InterfaceType) return null;
    if (ref.matches(type.element)) return type;
    for (final InterfaceType t in type.allSupertypes) {
      if (ref.matches(t.element)) return t;
    }
    return null;
  }

  /// True when [type] is [ref] or a subtype of it.
  static bool isSubtypeOf(DartType? type, ClassRef ref) {
    if (type is! InterfaceType) return false;
    final InterfaceElement element = type.element;
    if (ref.matches(element)) return true;
    return element.allSupertypes.any((InterfaceType t) => ref.matches(t.element));
  }

  /// Exactly [ref] (ignoring nullability).
  static bool isExactly(DartType? type, ClassRef ref) => type is InterfaceType && ref.matches(type.element);

  static bool isWidget(DartType? type) => isSubtypeOf(type, widget);

  static bool isWidgetElement(InterfaceElement element) => isSubtypeOf(element.thisType, widget);

  /// `List<Widget>` / `List<Widget>?` / `Iterable<Widget>`.
  static bool isWidgetList(DartType? type) {
    if (type is! InterfaceType) return false;
    if (!type.isDartCoreList && !type.isDartCoreIterable) return false;
    return type.typeArguments.length == 1 && isWidget(type.typeArguments.single);
  }

  /// A function returning a widget, e.g. `Widget Function(BuildContext, int)`.
  static bool isWidgetBuilder(DartType? type) => type is FunctionType && isWidget(type.returnType);

  static bool isNullable(DartType type) => type.nullabilitySuffix == NullabilitySuffix.question;
}
