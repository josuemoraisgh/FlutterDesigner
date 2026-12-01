# Guia para agentes neste repositório

Flutter Designer: editor visual de Flutter integrado ao VS Code. O app rodando em debug é a
superfície de design; o código Dart é a única fonte da verdade. Arquitetura: [docs/architecture.md](docs/architecture.md).
Para usar o designer **a partir de** um agente (MCP), veja [docs/agents.md](docs/agents.md).

## Pacotes

| Pasta | O que é | Testes |
|---|---|---|
| `packages/designer_code_engine` | Dart + analyzer: describe, edições validadas, registry, binding, MCP | `dart test` (pasta do pacote) |
| `packages/flutter_designer_runtime` | Pacote Flutter só de debug: binding, overlay, protocolo no VM service | `flutter test` |
| `packages/vscode_extension` | Extensão TypeScript; `src/core` não importa `vscode` | `npm test`, `npm run e2e -- --no-impeller` (também `e2e:basic`, `e2e:component`, `e2e:tools`, `e2e:source`), `node out/test/vscode/runVsCodeTests.js --no-impeller` |
| `examples/cadastro_app` | App usado pelos testes ponta a ponta | — |

## Regras

* **SOLID** em todo código novo:
  * pontos de extensão são interfaces registradas (`EditOperation`, `ValueCodec`, `EventActionBuilder`,
    `StateManagementAdapter`, `McpTool`, `WidgetProvider`);
  * dependências entram pelo construtor;
  * o `core` da extensão nunca importa `vscode`.
* Edições de código sempre pela AST (analyzer + ChangeBuilder), nunca por regex ou string replace.
* Toda operação de edição passa pela transação: planejar → validar → reparar `const` → formatar.
  Testes de engine usam o matcher `has()`, que ignora quebras de linha.
* Documente decisões novas em `docs/adr/` e atualize `docs/protocol.md` ao mudar APIs.
* Limitações: [docs/limitations.md](docs/limitations.md) é a lista única. Ao descobrir uma, registre
  com novo ID; ao resolver, marque 🟢 com data, commit e como (nunca apague).
* Nenhuma tecnologia (provider, bloc…) entra no código do motor: deduza pela forma das APIs
  ([ADR 0012](docs/adr/0012-dependency-inference.md)) e teste com os pacotes reais do projeto de teste,
  incluindo o que **não** pode aparecer.
* Flutter mínimo: **3.50**. O Material mora em `material_ui` e `ChangeNotifier` em `package:listen`;
  compare classes com `ClassRef` (`movable` / `inPackage`), nunca só pelo nome.

## Armadilhas do ambiente

* Máquina sem D3D11 (RDP): apps Windows precisam de `--no-enable-impeller`; os testes aceitam
  `--no-impeller`.
* `flutter run` no Windows às vezes falha com C1083 (corrida do cpp_client_wrapper); os testes repetem.
* Se um E2E cair no meio, o `cadastro_app.exe` pode ficar aberto: encerre o processo antes de rodar de
  novo (LNK1168).
* Heredocs longos com aspas misturadas falham no bash daqui: escreva scripts num arquivo.
* Analyzer frio leva ~20 s na primeira resolução; aqueça o motor antes de medir tempo. O
  `dart_test.yaml` do motor triplica o tempo limite dos testes por isso.
* No bash daqui, barras invertidas em heredocs são consumidas: para trechos com regex, escreva o script
  de correção com a ferramenta de arquivo e use strings cruas (`r"""…"""`) no Python.
