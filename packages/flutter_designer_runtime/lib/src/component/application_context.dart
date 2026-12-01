import 'dart:async';

import 'package:flutter/widgets.dart';

import '../designer_controller.dart';
import '../protocol.dart';

/// Application Context (§28): the app's own `main()` ran — its services,
/// providers, theme, localizations and router are all up — and the
/// component is shown as a page on top of the app's root [Navigator]. It
/// sees everything the app put above that Navigator, with no knowledge of
/// which technologies built it. Design, hit testing and the tree are then
/// focused on that page.
class ApplicationContextHost {
  ApplicationContextHost({
    required this.component,
    required this.page,
    required this.controller,
    this.timeout = const Duration(seconds: 30),
    this.pollInterval = const Duration(milliseconds: 100),
  });

  final String component;

  /// Builds the component (with its page chrome); called on every rebuild,
  /// so hot reload re-creates it with the current arguments.
  final Widget Function() page;
  final DesignerController controller;
  final Duration timeout;
  final Duration pollInterval;

  /// Route name of the component page (visible in the app's navigator).
  static const String routeName = '/flutter_designer/component';

  final GlobalKey _pageKey = GlobalKey(debugLabel: 'flutter_designer.componentPage');
  Timer? _timer;
  Route<void>? _route;

  /// Whether the component page was pushed.
  bool get shown => _route != null;

  /// The component page's element (the design root while it is mounted).
  Element? get pageElement => _pageKey.currentContext as Element?;

  /// Waits for the app to build its root Navigator (it may first show a
  /// splash or await initialization), then pushes the component page.
  void start() {
    final int maxTicks = timeout.inMicroseconds ~/ pollInterval.inMicroseconds;
    _timer = Timer.periodic(pollInterval, (Timer timer) {
      if (_tryShow()) {
        timer.cancel();
      } else if (timer.tick >= maxTicks) {
        timer.cancel();
        controller.events.post(DesignerEvents.componentError, <String, Object?>{
          'component': component,
          'message':
              'Application Context: the app did not build a Navigator within ${timeout.inSeconds} s, so $component '
              'could not be shown inside it. Use the material, cupertino or minimal environment instead.',
        });
      }
    });
  }

  void stop() => _timer?.cancel();

  bool _tryShow() {
    final NavigatorState? navigator = rootNavigator(WidgetsBinding.instance.rootElement);
    if (navigator == null) return false;
    final Route<void> route = PageRouteBuilder<void>(
      settings: const RouteSettings(name: routeName),
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (BuildContext context, Animation<double> animation, Animation<double> secondary) =>
          KeyedSubtree(key: _pageKey, child: page()),
    );
    _route = route;
    unawaited(navigator.push(route).then((_) => controller.focusOn(null)));
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.focusOn(pageElement));
    WidgetsBinding.instance.scheduleFrame();
    return true;
  }

  /// The app's outermost [Navigator] under [root], if built yet.
  static NavigatorState? rootNavigator(Element? root) {
    NavigatorState? found;
    void visit(Element element) {
      if (found != null) return;
      if (element is StatefulElement && element.state is NavigatorState) {
        found = element.state as NavigatorState;
        return;
      }
      element.visitChildElements(visit);
    }

    root?.visitChildElements(visit);
    return found;
  }
}
