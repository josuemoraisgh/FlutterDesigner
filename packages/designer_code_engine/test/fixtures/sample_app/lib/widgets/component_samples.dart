import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../state/cart_model.dart';

enum StatusPedido { aberto, pago, enviado }

/// A model the class itself offers a sample of.
class Produto {
  const Produto({required this.nome, required this.preco});

  final String nome;
  final double preco;

  static const Produto exemplo = Produto(nome: 'Café', preco: 9.9);
}

/// A model built from its constructor (no sample offered).
class Endereco {
  const Endereco({required this.rua, required this.numero});

  final String rua;
  final int numero;
}

/// A model the project offers a design-time factory for, in Dart.
class Cliente {
  const Cliente({required this.id, required this.nome, required this.fonte});

  final int id;
  final String nome;
  final Fonte fonte;
}

Cliente previewCliente() => const Cliente(id: 1, nome: 'João Silva', fonte: FonteLocal());

/// Abstract: nothing can produce one on its own.
abstract class Fonte {
  const Fonte();
}

class FonteLocal extends Fonte {
  const FonteLocal();
}

/// Every kind of required parameter the preview values can provide.
class ProdutoTile extends StatelessWidget {
  const ProdutoTile({
    super.key,
    required this.produto,
    required this.endereco,
    required this.titulo,
    required this.quantidade,
    required this.ativo,
    required this.cor,
    required this.icone,
    required this.status,
    required this.tags,
    required this.data,
    required this.onTap,
    required this.onQuantidade,
    required this.formatar,
    required this.leading,
    this.subtitulo,
  });

  final Produto produto;
  final Endereco endereco;
  final String titulo;
  final int quantidade;
  final bool ativo;
  final Color cor;
  final IconData icone;
  final StatusPedido status;
  final List<String> tags;
  final DateTime data;
  final VoidCallback onTap;
  final ValueChanged<int> onQuantidade;
  final String Function(double valor) formatar;
  final Widget leading;
  final String? subtitulo;

  @override
  Widget build(BuildContext context) => ListTile(leading: leading, title: Text(titulo), subtitle: Text(formatar(produto.preco)), onTap: onTap);
}

/// Uses the project's Dart factory for its model.
class ClienteResumo extends StatelessWidget {
  const ClienteResumo({super.key, required this.cliente});

  final Cliente cliente;

  @override
  Widget build(BuildContext context) => Text(cliente.nome);
}

/// Cannot be previewed without design-time data: `Fonte` is abstract.
class FonteBadge extends StatelessWidget {
  const FonteBadge({super.key, required this.fonte});

  final Fonte fonte;

  @override
  Widget build(BuildContext context) => const Icon(Icons.storage);
}

/// Reads a dependency from the tree: needs it provided above (§29).
class CarrinhoBadge extends StatelessWidget {
  const CarrinhoBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final CartModel cart = context.watch<CartModel>();
    return Badge(label: Text('${cart.count}'), child: const Icon(Icons.shopping_cart));
  }
}

/// A full screen: its State builds a Scaffold (§25).
class PerfilPage extends StatefulWidget {
  const PerfilPage({super.key, required this.usuario});

  final String usuario;

  @override
  State<PerfilPage> createState() => _PerfilPageState();
}

class _PerfilPageState extends State<PerfilPage> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(appBar: AppBar(title: Text(widget.usuario)));
  }
}

/// Provided by the app above its MaterialApp (a project InheritedWidget).
class Empresa extends InheritedWidget {
  const Empresa({super.key, required this.nome, required super.child});

  final String nome;

  static Empresa of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<Empresa>()!;

  @override
  bool updateShouldNotify(Empresa oldWidget) => nome != oldWidget.nome;
}

/// Reads what the app provides: runs best in the Application Context (§28).
class EmpresaBadge extends StatelessWidget {
  const EmpresaBadge({super.key});

  @override
  Widget build(BuildContext context) => Text(Empresa.of(context).nome);
}
