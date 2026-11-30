import 'widget_definition.dart';

/// Curated Flutter SDK palette entries (data, not UI code).
///
/// Every template is validated against the installed Flutter SDK by the test
/// suite (`test/registry_test.dart` inserts each one and requires zero
/// analysis errors), so the catalog cannot silently drift from the SDK.
class SdkCatalogProvider implements WidgetProvider {
  const SdkCatalogProvider();

  static const String group = 'Flutter SDK';

  @override
  String get name => 'sdk';

  @override
  Future<List<WidgetDefinition>> definitions() async => catalog;

  static WidgetDefinition _w(
    String className, {
    required String category,
    required String template,
    String importId = 'flutter:widgets',
    String? constructor,
    bool constCapable = false,
    String? wrap,
    String? slot,
    String? icon,
    String? description,
    List<String> keywords = const <String>[],
    List<String> important = const <String>[],
    String? id,
  }) => WidgetDefinition(
    id: id ?? 'sdk:$className${constructor == null ? '' : '.$constructor'}',
    className: className,
    constructor: constructor,
    displayName: constructor == null ? className : '$className.$constructor',
    category: category,
    group: group,
    source: WidgetSource.sdk,
    importId: importId,
    template: template,
    constCapable: constCapable,
    wrapTemplate: wrap,
    defaultSlot: slot,
    icon: icon,
    description: description,
    keywords: keywords,
    importantProperties: important,
  );

  static const String _m = 'flutter:material';
  static const String _c = 'flutter:cupertino';

  static final List<WidgetDefinition> catalog = <WidgetDefinition>[
    // ---------------------------------------------------------------- Layout
    _w('Row', category: 'Layout', template: '@{Row}(children: [])', constCapable: true,
        wrap: r'@{Row}(children: [$child])', slot: 'children', icon: 'split-horizontal',
        description: 'Lays out children horizontally.', important: <String>['mainAxisAlignment', 'crossAxisAlignment', 'spacing']),
    _w('Column', category: 'Layout', template: '@{Column}(children: [])', constCapable: true,
        wrap: r'@{Column}(children: [$child])', slot: 'children', icon: 'split-vertical',
        description: 'Lays out children vertically.', important: <String>['mainAxisAlignment', 'crossAxisAlignment', 'spacing']),
    _w('Stack', category: 'Layout', template: '@{Stack}(children: [])', constCapable: true,
        wrap: r'@{Stack}(children: [$child])', slot: 'children', icon: 'layers',
        description: 'Overlaps children; position them with Positioned.'),
    _w('Wrap', category: 'Layout', template: '@{Wrap}(children: [])', constCapable: true,
        wrap: r'@{Wrap}(children: [$child])', slot: 'children', icon: 'word-wrap'),
    _w('Container', category: 'Layout', template: '@{Container}(width: 100, height: 100, color: @{Colors|flutter:material}.blue)',
        wrap: r'@{Container}(child: $child)', slot: 'child', icon: 'primitive-square',
        important: <String>['width', 'height', 'color', 'padding', 'margin', 'alignment', 'decoration']),
    _w('SizedBox', category: 'Layout', template: '@{SizedBox}(width: 100, height: 100)', constCapable: true,
        wrap: r'@{SizedBox}(width: 100, child: $child)', slot: 'child', icon: 'screen-normal',
        important: <String>['width', 'height']),
    _w('Padding', category: 'Layout', template: '@{Padding}(padding: @{EdgeInsets}.all(8))', constCapable: true,
        wrap: r'@{Padding}(padding: const @{EdgeInsets}.all(8), child: $child)', slot: 'child', icon: 'whitespace',
        important: <String>['padding']),
    _w('Center', category: 'Layout', template: '@{Center}()', constCapable: true,
        wrap: r'@{Center}(child: $child)', slot: 'child', icon: 'layout-centered'),
    _w('Align', category: 'Layout', template: '@{Align}(alignment: @{Alignment}.center)', constCapable: true,
        wrap: r'@{Align}(alignment: @{Alignment}.center, child: $child)', slot: 'child', icon: 'symbol-ruler',
        important: <String>['alignment']),
    _w('Expanded', category: 'Layout', template: '@{Expanded}(child: @{SizedBox}())', constCapable: true,
        wrap: r'@{Expanded}(child: $child)', slot: 'child', icon: 'arrow-both', important: <String>['flex']),
    _w('Flexible', category: 'Layout', template: '@{Flexible}(child: @{SizedBox}())', constCapable: true,
        wrap: r'@{Flexible}(child: $child)', slot: 'child', icon: 'arrow-both', important: <String>['flex', 'fit']),
    _w('Spacer', category: 'Layout', template: '@{Spacer}()', constCapable: true, icon: 'arrow-both'),
    _w('Positioned', category: 'Layout', template: '@{Positioned}(left: 0, top: 0, child: @{SizedBox}())',
        constCapable: true, wrap: r'@{Positioned}(left: 0, top: 0, child: $child)', slot: 'child', icon: 'pinned',
        important: <String>['left', 'top', 'right', 'bottom', 'width', 'height']),
    _w('AspectRatio', category: 'Layout', template: '@{AspectRatio}(aspectRatio: 16 / 9)', constCapable: true,
        wrap: r'@{AspectRatio}(aspectRatio: 16 / 9, child: $child)', slot: 'child', icon: 'screen-full'),
    _w('FractionallySizedBox', category: 'Layout', template: '@{FractionallySizedBox}(widthFactor: 0.5)',
        constCapable: true, wrap: r'@{FractionallySizedBox}(widthFactor: 0.5, child: $child)', slot: 'child'),
    _w('ConstrainedBox', category: 'Layout',
        template: '@{ConstrainedBox}(constraints: @{BoxConstraints}(maxWidth: 400))', constCapable: true,
        wrap: r'@{ConstrainedBox}(constraints: const @{BoxConstraints}(maxWidth: 400), child: $child)', slot: 'child'),
    _w('Card', category: 'Layout', importId: _m, template: '@{Card}(child: @{Padding|flutter:widgets}(padding: @{EdgeInsets|flutter:widgets}.all(16), child: @{Text|flutter:widgets}(\'Card\')))',
        constCapable: true, wrap: r'@{Card}(child: $child)', slot: 'child', icon: 'credit-card'),
    _w('Divider', category: 'Layout', importId: _m, template: '@{Divider}()', constCapable: true, icon: 'dash'),

    // ------------------------------------------------------- Text & display
    _w('Text', category: 'Text & Display', template: "@{Text}('Text')", constCapable: true, icon: 'symbol-text',
        important: <String>['style', 'textAlign', 'maxLines', 'overflow']),
    _w('Icon', category: 'Text & Display', template: '@{Icon}(@{Icons|flutter:material}.star)', constCapable: true,
        icon: 'star-empty', important: <String>['size', 'color']),
    _w('Image', id: 'sdk:Image.network', constructor: 'network', category: 'Text & Display',
        template: "@{Image}.network('https://picsum.photos/200')", icon: 'file-media'),
    _w('Placeholder', category: 'Text & Display', template: '@{Placeholder}()', constCapable: true, icon: 'debug-stackframe-dot'),
    _w('CircularProgressIndicator', category: 'Text & Display', importId: _m,
        template: '@{CircularProgressIndicator}()', constCapable: true, icon: 'loading'),
    _w('LinearProgressIndicator', category: 'Text & Display', importId: _m,
        template: '@{LinearProgressIndicator}()', constCapable: true, icon: 'loading'),
    _w('Chip', category: 'Text & Display', importId: _m, template: "@{Chip}(label: @{Text|flutter:widgets}('Chip'))",
        constCapable: true, icon: 'tag'),
    _w('ListTile', category: 'Text & Display', importId: _m,
        template: "@{ListTile}(leading: @{Icon|flutter:widgets}(@{Icons}.person), title: @{Text|flutter:widgets}('Title'), subtitle: @{Text|flutter:widgets}('Subtitle'))",
        constCapable: true, slot: 'title', icon: 'list-flat'),
    _w('CircleAvatar', category: 'Text & Display', importId: _m,
        template: "@{CircleAvatar}(child: @{Text|flutter:widgets}('A'))", constCapable: true, icon: 'account'),

    // ------------------------------------------------------------- Input
    _w('TextField', category: 'Input', importId: _m,
        template: "@{TextField}(decoration: @{InputDecoration}(labelText: 'Label'))", constCapable: true,
        icon: 'symbol-string', important: <String>['decoration', 'controller', 'keyboardType', 'obscureText']),
    _w('TextFormField', category: 'Input', importId: _m,
        template: "@{TextFormField}(decoration: const @{InputDecoration}(labelText: 'Label'))",
        icon: 'symbol-string', important: <String>['decoration', 'validator', 'controller']),
    _w('Checkbox', category: 'Input', importId: _m, template: '@{Checkbox}(value: false, onChanged: (value) {})',
        icon: 'check'),
    _w('Switch', category: 'Input', importId: _m, template: '@{Switch}(value: false, onChanged: (value) {})',
        icon: 'settings-gear'),
    _w('Slider', category: 'Input', importId: _m, template: '@{Slider}(value: 0.5, onChanged: (value) {})',
        icon: 'settings'),
    _w('DropdownButton', category: 'Input', importId: _m,
        template: "@{DropdownButton}<String>(value: 'A', items: const [@{DropdownMenuItem}(value: 'A', child: @{Text|flutter:widgets}('A')), @{DropdownMenuItem}(value: 'B', child: @{Text|flutter:widgets}('B'))], onChanged: (value) {})",
        icon: 'triangle-down'),

    // ------------------------------------------------------------ Buttons
    _w('ElevatedButton', category: 'Buttons', importId: _m,
        template: "@{ElevatedButton}(onPressed: () {}, child: const @{Text|flutter:widgets}('Button'))",
        slot: 'child', icon: 'debug-start', important: <String>['onPressed', 'style', 'child']),
    _w('FilledButton', category: 'Buttons', importId: _m,
        template: "@{FilledButton}(onPressed: () {}, child: const @{Text|flutter:widgets}('Button'))",
        slot: 'child', icon: 'debug-start'),
    _w('OutlinedButton', category: 'Buttons', importId: _m,
        template: "@{OutlinedButton}(onPressed: () {}, child: const @{Text|flutter:widgets}('Button'))",
        slot: 'child', icon: 'debug-start'),
    _w('TextButton', category: 'Buttons', importId: _m,
        template: "@{TextButton}(onPressed: () {}, child: const @{Text|flutter:widgets}('Button'))",
        slot: 'child', icon: 'debug-start'),
    _w('IconButton', category: 'Buttons', importId: _m,
        template: '@{IconButton}(onPressed: () {}, icon: const @{Icon|flutter:widgets}(@{Icons}.add))', icon: 'add'),
    _w('FloatingActionButton', category: 'Buttons', importId: _m,
        template: '@{FloatingActionButton}(onPressed: () {}, child: const @{Icon|flutter:widgets}(@{Icons}.add))',
        slot: 'child', icon: 'add'),

    // ---------------------------------------------------------- Structure
    _w('Scaffold', category: 'Structure', importId: _m,
        template: "@{Scaffold}(appBar: @{AppBar}(title: @{Text|flutter:widgets}('Title')), body: @{Center|flutter:widgets}(child: @{Text|flutter:widgets}('Body')))",
        constCapable: true, slot: 'body', icon: 'window'),
    _w('AppBar', category: 'Structure', importId: _m, template: "@{AppBar}(title: const @{Text|flutter:widgets}('Title'))",
        slot: 'title', icon: 'layout-panel-off'),
    _w('Drawer', category: 'Structure', importId: _m, template: '@{Drawer}(child: @{ListView|flutter:widgets}(children: []))',
        constCapable: true, slot: 'child', icon: 'layout-sidebar-left'),
    _w('NavigationBar', category: 'Structure', importId: _m,
        template: "@{NavigationBar}(destinations: const [@{NavigationDestination}(icon: @{Icon|flutter:widgets}(@{Icons}.home), label: 'Home'), @{NavigationDestination}(icon: @{Icon|flutter:widgets}(@{Icons}.settings), label: 'Settings')])",
        icon: 'layout-panel'),
    _w('BottomNavigationBar', category: 'Structure', importId: _m,
        template: "@{BottomNavigationBar}(items: const [@{BottomNavigationBarItem|flutter:widgets}(icon: @{Icon|flutter:widgets}(@{Icons}.home), label: 'Home'), @{BottomNavigationBarItem|flutter:widgets}(icon: @{Icon|flutter:widgets}(@{Icons}.settings), label: 'Settings')])",
        icon: 'layout-panel'),
    _w('SafeArea', category: 'Structure', template: '@{SafeArea}(child: @{SizedBox}())', constCapable: true,
        wrap: r'@{SafeArea}(child: $child)', slot: 'child', icon: 'shield'),

    // ---------------------------------------------------------- Scrolling
    _w('ListView', category: 'Scrolling', template: '@{ListView}(children: [])', constCapable: true,
        wrap: r'@{ListView}(children: [$child])', slot: 'children', icon: 'list-unordered'),
    _w('ListView', id: 'sdk:ListView.builder', constructor: 'builder', category: 'Scrolling',
        template: "@{ListView}.builder(itemCount: 10, itemBuilder: (context, index) => @{ListTile|flutter:material}(title: @{Text}('Item \$index')))",
        icon: 'list-unordered'),
    _w('SingleChildScrollView', category: 'Scrolling', template: '@{SingleChildScrollView}(child: @{Column}(children: []))',
        constCapable: true, wrap: r'@{SingleChildScrollView}(child: $child)', slot: 'child', icon: 'list-selection'),
    _w('GridView', id: 'sdk:GridView.count', constructor: 'count', category: 'Scrolling',
        template: '@{GridView}.count(crossAxisCount: 2, children: [])', slot: 'children', icon: 'symbol-array'),

    // ------------------------------------------------- Interaction/effects
    _w('GestureDetector', category: 'Interaction', template: '@{GestureDetector}(onTap: () {}, child: @{SizedBox}())',
        wrap: r'@{GestureDetector}(onTap: () {}, child: $child)', slot: 'child', icon: 'hand'),
    _w('InkWell', category: 'Interaction', importId: _m, template: '@{InkWell}(onTap: () {}, child: @{SizedBox|flutter:widgets}())',
        wrap: r'@{InkWell}(onTap: () {}, child: $child)', slot: 'child', icon: 'hand'),
    _w('Opacity', category: 'Interaction', template: '@{Opacity}(opacity: 0.5, child: @{SizedBox}())', constCapable: true,
        wrap: r'@{Opacity}(opacity: 0.5, child: $child)', slot: 'child', icon: 'eye'),
    _w('Visibility', category: 'Interaction', template: '@{Visibility}(child: @{SizedBox}())', constCapable: true,
        wrap: r'@{Visibility}(child: $child)', slot: 'child', icon: 'eye'),
    _w('ClipRRect', category: 'Interaction',
        template: '@{ClipRRect}(borderRadius: @{BorderRadius}.all(@{Radius}.circular(8)), child: @{SizedBox}())',
        constCapable: true, wrap: r'@{ClipRRect}(borderRadius: const @{BorderRadius}.all(@{Radius}.circular(8)), child: $child)',
        slot: 'child', icon: 'primitive-square'),
    _w('Tooltip', category: 'Interaction', importId: _m, template: "@{Tooltip}(message: 'Tooltip', child: @{Icon|flutter:widgets}(@{Icons}.info))",
        constCapable: true, wrap: r"@{Tooltip}(message: 'Tooltip', child: $child)", slot: 'child', icon: 'comment'),
    _w('Hero', category: 'Interaction', template: "@{Hero}(tag: 'hero', child: @{SizedBox}())", constCapable: true,
        wrap: r"@{Hero}(tag: 'hero', child: $child)", slot: 'child', icon: 'star-full'),
    _w('Builder', category: 'Interaction', template: '@{Builder}(builder: (context) => const @{SizedBox}())',
        wrap: r'@{Builder}(builder: (context) => $child)', icon: 'tools'),
    _w('Semantics', category: 'Interaction', template: "@{Semantics}(label: 'Label', child: @{SizedBox}())",
        constCapable: true, wrap: r"@{Semantics}(label: 'Label', child: $child)", slot: 'child', icon: 'accessibility'),

    // ----------------------------------------------------------- Cupertino
    _w('CupertinoButton', category: 'Cupertino', importId: _c,
        template: "@{CupertinoButton}(onPressed: () {}, child: const @{Text|flutter:widgets}('Button'))",
        slot: 'child', icon: 'debug-start'),
    _w('CupertinoSwitch', category: 'Cupertino', importId: _c,
        template: '@{CupertinoSwitch}(value: false, onChanged: (value) {})', icon: 'settings-gear'),
    _w('CupertinoSlider', category: 'Cupertino', importId: _c,
        template: '@{CupertinoSlider}(value: 0.5, onChanged: (value) {})', icon: 'settings'),
    _w('CupertinoTextField', category: 'Cupertino', importId: _c,
        template: "@{CupertinoTextField}(placeholder: 'Placeholder')", constCapable: true, icon: 'symbol-string'),
    _w('CupertinoActivityIndicator', category: 'Cupertino', importId: _c,
        template: '@{CupertinoActivityIndicator}()', constCapable: true, icon: 'loading'),
  ];
}
