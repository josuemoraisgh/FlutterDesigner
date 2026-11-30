# ADR 0011 — Agentes de IA via MCP sobre o motor de código

**Status:** aceito

## Contexto
Queremos que agentes de IA possam produzir UI e que o usuário refine no visual, sem perder controle.
Edição textual livre feita por agentes quebra código, perde imports e `const`, e não mostra o
resultado. O motor já faz edições semânticas validadas, e o runtime já sabe selecionar, capturar a
tela e recarregar.

## Decisão
* **Servidor MCP no próprio motor** (`designer_code_engine mcp`, stdio, JSON-RPC delimitado por
  linha). Ele funciona sem o VS Code e com qualquer agente.
  * Cada ferramenta é uma classe `McpTool` registrada no `McpServer` (OCP).
  * As ferramentas usam o facade do motor: as mesmas operações, validações e reparos da UI.
  * O `edit` grava em disco só depois de validar, protege arquivos sujos no editor e faz hot reload.
* **Ponte da sessão ao vivo por arquivo.** A extensão publica `.dart_tool/flutter_designer/session.json`.
  * Conteúdo: URI do VM service, modo, seleção e arquivos sujos.
  * O `SessionBridge` fica no `core`, depende só de um `Pick` da sessão (ISP) e escreve por uma porta
    `SnapshotSink`.
  * O MCP lê esse arquivo e fala com o app pelo VM service (`package:vm_service`): seleção, screenshot
    (`ext.flutter_designer.*`) e reload pelo serviço `reloadSources` do flutter_tools.
  * Arquivo em vez de socket: sem porta aberta, sem descoberta, ignorado pelo git. A mesma URI já é o
    que o flutter_tools grava com `--vmservice-out-file`.
* **Descoberta.**
  * No VS Code 1.101+, o servidor é registrado por `lm.registerMcpServerDefinitionProvider`.
  * Para outros agentes, o comando "Configure AI Agents" grava `.mcp.json` / `.cursor/mcp.json`. O
    comando é autônomo (`dart --packages=… bin/designer_code_engine.dart mcp …` ou o executável AOT).
* **Contexto para chats sem MCP.** "Copy Selection for AI Chat" gera um markdown com o alvo das
  ferramentas.

## Consequências
* O agente produz pelas mesmas garantias do editor visual, e o usuário vê cada mudança no app.
* As edições do agente não entram no histórico de undo do designer (entram no do editor e no git).
* O motor do MCP é um segundo processo de analyzer, com ~20 s de aquecimento na primeira chamada.
* Validado por:
  * `test/mcp_test.dart`: protocolo e ferramentas sobre uma cópia temporária do projeto;
  * testes unitários do `SessionBridge`;
  * um passo do E2E em que um cliente MCP de verdade lê a seleção do usuário, captura a tela, edita um
    texto (o app recarrega) e aponta um widget que a sessão do designer passa a selecionar;
  * o teste de integração no VS Code.
