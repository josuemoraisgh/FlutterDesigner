# ADR 0008 — Coordenação de hot reload "exatamente uma vez"

**Status:** aceito

## Contexto
O Dart-Code recarrega ao salvar (`dart.flutterHotReloadOnSave`, padrão `manual`; saves programáticos
contam como manuais). Disparar nosso reload também causaria reload duplo; não disparar quebraria quando a
opção é `never` ou fora do Dart-Code.

## Decisão
`ReloadCoordinator.afterSave`: espera o evento `reassembled` do runtime por `flutterDesigner.reloadWaitMs`
(só quando há sessão VS Code e a opção não é `never`); se não veio, dispara via DAP (`hotReload`) ou via o
serviço `reloadSources` que o `flutter_tools` registra no VM Service. Falha de reload → rollback do texto.

## Consequências
Verificado no VS Code: um único "Reloaded 1 of 1069 libraries". Em automação (`flutter run --machine`), o
coordenador dispara diretamente.
