# ADR 0006 — Widget Registry: catálogo como dados, autodescoberta e metadados declarativos

**Status:** aceito

## Decisão
* SDK: catálogo curado em dados (`SdkCatalogProvider`), templates com `@{Classe|biblioteca}` qualificados por
  arquivo (imports/prefixos corretos). Um teste insere cada template na fixture e exige zero erros.
* Projeto: autodescoberta por element model; defaults de design seguros; parâmetros sem default seguro
  exigem entrada do usuário (`requiresInput`), nunca código inválido.
* Pacotes: (1) `flutter_designer.yaml` no pacote — mecanismo "designer aware" sem dependência de runtime nem
  annotation; (2) autodescoberta sob demanda dos exports públicos.
* Projeto pode sobrescrever/declarar via `flutter_designer.yaml` na raiz.

## Por que arquivo externo e não annotation (por enquanto)
Annotations exigiriam que o pacote dependa de um pacote nosso e que o engine leia metadados constantes —
viável depois (`@DesignerWidget` lido via element model), mas o YAML funciona hoje para qualquer pacote,
inclusive de terceiros sem cooperação do autor (o projeto declara em nome do pacote).

## Consequências
Material/Cupertino resolvem para `material_ui`/`cupertino_ui` ou SDK conforme o projeto (Flutter 3.47+).
