# ADR 0004 — Protocolo IDE ↔ runtime sobre o VM Service

**Status:** aceito

## Contexto
A extensão precisa falar com o app (§44, §47). Abrir um servidor próprio no app exigiria porta, token e
cuidado com exposição na rede.

## Decisão
Usar o VM Service já existente em debug: service extensions `ext.flutter_designer.*` e eventos
`postEvent` no stream `Extension`. A URI vem do evento DAP `dart.debuggerUris` (sessões do Dart-Code) ou
é colada pelo usuário (`Attach`). Protocolo versionado com handshake e capabilities.

## Consequências
* Nenhuma porta nova; herda loopback + código secreto da URI; desaparece quando o debug termina.
* Funciona com qualquer cliente (Dart-Code, `flutter run --machine`, DDS compartilhado com DevTools).
* Parâmetros são strings (JSON para estruturas). Eventos são best-effort; a IDE ressincroniza por
  `getTree`/`getState` após `reassembled`, `treeChanged` e hot restart.
