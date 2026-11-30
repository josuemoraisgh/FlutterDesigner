import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Design-time device emulation: logical size, pixel ratio, text scale and
/// platform brightness applied to the running app through `MediaQuery`.
///
/// Nothing in the app changes: it simply sees a different `MediaQuery`
/// (exactly what it would see on that device), so responsive layouts,
/// `LayoutBuilder`s and `ThemeMode.system` react live.
@immutable
class ViewportConfig {
  const ViewportConfig({this.size, this.devicePixelRatio, this.textScale, this.brightness});

  factory ViewportConfig.fromParams(Map<String, String> params) {
    final double? width = double.tryParse(params['width'] ?? '');
    final double? height = double.tryParse(params['height'] ?? '');
    final String? brightness = params['brightness'];
    return ViewportConfig(
      size: width != null && height != null && width > 0 && height > 0 ? Size(width, height) : null,
      devicePixelRatio: double.tryParse(params['devicePixelRatio'] ?? ''),
      textScale: double.tryParse(params['textScale'] ?? ''),
      brightness: brightness == 'dark'
          ? Brightness.dark
          : brightness == 'light'
              ? Brightness.light
              : null,
    );
  }

  /// Logical size of the emulated screen (null: the real window).
  final Size? size;
  final double? devicePixelRatio;
  final double? textScale;
  final Brightness? brightness;

  bool get isIdentity => size == null && devicePixelRatio == null && textScale == null && brightness == null;

  Map<String, Object?> toJson() => <String, Object?>{
    if (size != null) 'width': size!.width,
    if (size != null) 'height': size!.height,
    'devicePixelRatio': ?devicePixelRatio,
    'textScale': ?textScale,
    if (brightness != null) 'brightness': brightness!.name,
  };
}

/// Hosts the app under the emulated viewport. The app child keeps its
/// GlobalKey, so switching viewports reparents it without losing state.
class ViewportFrame extends StatelessWidget {
  const ViewportFrame({super.key, required this.viewport, required this.child});

  final ValueListenable<ViewportConfig?> viewport;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ViewportConfig?>(
      valueListenable: viewport,
      child: child,
      builder: (BuildContext context, ViewportConfig? config, Widget? app) {
        if (config == null || config.isIdentity) return app!;
        final MediaQueryData base = MediaQuery.of(context);
        final Size size = config.size ?? base.size;
        final MediaQueryData data = base.copyWith(
          size: size,
          devicePixelRatio: config.devicePixelRatio ?? base.devicePixelRatio,
          textScaler: config.textScale == null ? base.textScaler : TextScaler.linear(config.textScale!),
          platformBrightness: config.brightness ?? base.platformBrightness,
          padding: config.size == null ? base.padding : EdgeInsets.zero,
          viewPadding: config.size == null ? base.viewPadding : EdgeInsets.zero,
        );
        final Widget emulated = MediaQuery(data: data, child: app!);
        if (config.size == null) return emulated;
        return ColoredBox(
          color: const Color(0xFF3C3F41),
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox.fromSize(size: size, child: ClipRect(child: emulated)),
            ),
          ),
        );
      },
    );
  }
}
