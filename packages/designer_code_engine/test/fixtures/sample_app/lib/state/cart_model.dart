import 'package:flutter/foundation.dart';

/// Shopping cart exposed with package:provider (ChangeNotifierProvider).
class CartModel extends ChangeNotifier {
  final List<String> _items = <String>[];
  double _total = 0;

  int get count => _items.length;
  double get total => _total;
  String get summary => '$count itens';

  void add(String name, {required double price}) {
    _items.add(name);
    _total += price;
    notifyListeners();
  }

  void clear() {
    _items.clear();
    _total = 0;
    notifyListeners();
  }

  @override
  void dispose() {
    _items.clear();
    super.dispose();
  }
}
