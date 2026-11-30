# ADR 0003 — Edições semânticas com `package:analyzer` em processo próprio

**Status:** aceito

## Contexto
Edições precisam de tipos resolvidos (parâmetros, enums, subtipos, const), imports corretos e validação
(§18, §49–53). Opções: (a) LSP do Analysis Server via Dart-Code (API interna, não exposta a outras
extensões; métodos `dart/textDocument/editableArguments` cobrem só argumentos simples); (b) analyzer em
processo próprio.

## Decisão
`designer_code_engine`: daemon Dart com `analyzer` 14.7 (AST + element model resolvidos), `analyzer_plugin`
`ChangeBuilder` (o mesmo mecanismo de imports dos assists do Analysis Server) e `dart_style`. Pipeline
transacional: resolve (overlay com o buffer do editor) → operação gera edições mínimas por offsets da AST →
aplica em memória → valida comparando erros antes/depois → repara `const` → formata se o arquivo já era
limpo → devolve conteúdo novo. Nada é escrito em disco pelo engine.

## Consequências
* Testável isoladamente (suíte roda contra Flutter real, incluindo inserir **todos** os templates do catálogo).
* Primeiro resolve ~20 s a frio (carrega o Flutter); depois, edição+validação em centenas de ms.
* Duplicamos memória com o Analysis Server do Dart-Code. Aceitável no MVP; a interface `AnalysisWorkspace`
  permite trocar por um backend LSP/DTD no futuro.
