/// Groups properties for the property editor. Data-driven (a lookup table),
/// so registry metadata can override it per widget without code changes.
abstract final class PropertyCategories {
  static const String common = 'Common';
  static const String layout = 'Layout';
  static const String appearance = 'Appearance';
  static const String typography = 'Typography';
  static const String behavior = 'Behavior';
  static const String accessibility = 'Accessibility';
  static const String events = 'Events';
  static const String advanced = 'Advanced';

  static const List<String> ordered = <String>[
    common,
    layout,
    appearance,
    typography,
    behavior,
    accessibility,
    events,
    advanced,
  ];

  static final Map<RegExp, String> _rules = <RegExp, String>{
    RegExp(r'^(key|clipBehavior|restorationId|dragStartBehavior|hitTestBehavior|filterQuality)$'): advanced,
    RegExp(r'^(semantic|semantics|excludeSemantics|tooltip|label$|hint)'): accessibility,
    RegExp(
      r'^(width|height|padding|margin|alignment|constraints|mainAxis|crossAxis|textDirection|verticalDirection'
      r'|textBaseline|flex|fit|spacing|runSpacing|runAlignment|direction|axis|scrollDirection|shrinkWrap'
      r'|left|top|right|bottom|start|end|widthFactor|heightFactor|aspectRatio|minWidth|maxWidth|minHeight'
      r'|maxHeight|itemExtent|physics|reverse|primary)',
    ): layout,
    RegExp(
      r'(color|Color|decoration|elevation|shape|border|Border|shadow|style$|^style|gradient|opacity|image$'
      r'|backgroundColor|foregroundColor|surfaceTint|icon$|iconSize|visualDensity|splash|highlight|focusColor'
      r'|hoverColor|thumb|track|overlay)',
    ): appearance,
    RegExp(r'(font|textAlign|maxLines|overflow|softWrap|textScaler|letterSpacing|wordSpacing|textHeight|locale|selectionColor)'):
        typography,
    RegExp(
      r'^(enabled|autofocus|focusNode|controller|readOnly|obscureText|keyboardType|textInputAction|autocorrect'
      r'|enableSuggestions|maxLength|value|groupValue|min$|max$|divisions|initialValue|selected|tristate'
      r'|isExpanded|isDense|statesController|mouseCursor|enableFeedback|canRequestFocus)',
    ): behavior,
  };

  static String categorize(String name, {required bool isEvent}) {
    if (isEvent) return events;
    for (final MapEntry<RegExp, String> rule in _rules.entries) {
      if (rule.key.hasMatch(name)) return rule.value;
    }
    return common;
  }
}
