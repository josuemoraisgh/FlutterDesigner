import 'package:material_ui/material_ui.dart';

/// A card showing a customer.
class ClienteCard extends StatelessWidget {
  const ClienteCard({super.key, required this.nome, required this.foto, this.ativo = true});

  /// Customer name.
  final String nome;

  /// Photo asset path.
  final String foto;

  final bool ativo;

  @override
  Widget build(BuildContext context) => Card(child: ListTile(title: Text(nome)));
}

/// Needs a domain object: cannot be instantiated without user input.
class PedidoTile extends StatelessWidget {
  const PedidoTile({super.key, required this.pedido});

  final Pedido pedido;

  @override
  Widget build(BuildContext context) => Text(pedido.codigo);
}

class Pedido {
  const Pedido(this.codigo);
  final String codigo;
}

class _PrivateWidget extends StatelessWidget {
  const _PrivateWidget();
  @override
  Widget build(BuildContext context) => const SizedBox();
}
