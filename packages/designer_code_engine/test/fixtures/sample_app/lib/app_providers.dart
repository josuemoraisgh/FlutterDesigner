import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get/get.dart';
import 'package:get_it/get_it.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'state/blocs.dart';
import 'state/cart_model.dart';
import 'state/getx_controller.dart';
import 'state/services.dart';

/// How the app provides its state (what the designer discovers).
Widget provideState(Widget child) => MultiProvider(
  providers: [
    Provider<AuthService>(create: (_) => AuthService()),
    ChangeNotifierProvider(create: (_) => CartModel()),
  ],
  child: MultiBlocProvider(
    providers: [
      BlocProvider<CounterCubit>(create: (_) => CounterCubit()),
      BlocProvider(create: (_) => TodoBloc()),
    ],
    child: child,
  ),
);

void registerServices() {
  GetIt.I.registerSingleton<Repositorio>(Repositorio());
  Get.put(ContadorController());
}
