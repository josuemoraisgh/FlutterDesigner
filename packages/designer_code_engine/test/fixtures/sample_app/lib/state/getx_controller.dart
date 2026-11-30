import 'package:get/get.dart';

class ContadorController extends GetxController {
  final RxInt total = 0.obs;

  void somar() => total.value++;
}
