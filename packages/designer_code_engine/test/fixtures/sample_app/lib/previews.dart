import 'package:flutter/widget_previews.dart';
import 'package:material_ui/material_ui.dart';

import 'widgets/cliente_card.dart';

@Preview(name: 'Cliente card', group: 'Clientes')
Widget clienteCardPreview() => const ClienteCard(nome: 'Ana Souza', foto: 'assets/logo.png');

/// Not a preview: no annotation.
Widget helper() => const SizedBox();
