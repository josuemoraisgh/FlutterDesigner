import 'package:flutter_riverpod/flutter_riverpod.dart';

final Provider<String> greetingProvider = Provider<String>((Ref ref) => 'Olá');

class Counter extends Notifier<int> {
  @override
  int build() => 0;

  void increment() => state++;
}

final NotifierProvider<Counter, int> counterProvider = NotifierProvider<Counter, int>(Counter.new);
