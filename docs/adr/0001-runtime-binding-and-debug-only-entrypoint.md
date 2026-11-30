# ADR 0001 — Runtime via binding próprio e entrypoint gerado (debug-only)

**Status:** aceito

## Contexto
O designer precisa interceptar ponteiro/teclado e desenhar overlay sobre o app real, sem exigir mudanças no
código do usuário e sem nenhum resquício em release (§46). Opções:

1. Usuário embrulha o app (`runApp(Designer.wrap(MyApp()))`) — invasivo, e o código fica no `lib/`.
2. Só Flutter Inspector (`ext.flutter.inspector.show`) — sem overlay customizável, sem drop targets, sem
   bloqueio controlado de teclado.
3. **Binding próprio instalado antes do `main()` do usuário**, por um entrypoint gerado.

## Decisão
Opção 3. `.dart_tool/flutter_designer/designer_main.dart` (gerado pelo engine) chama
`DesignerBinding.ensureInitialized(projectRoots: …)` e depois o `main()` do app. Como `runApp` usa
`WidgetsFlutterBinding.ensureInitialized()`, o nosso binding (subclasse) é reutilizado e
`wrapWithDefaultView` insere a `DesignerSurface` entre a `View` e o app.

O runtime é **dev_dependency**; só o entrypoint gerado (fora de `lib/`) o importa. O Dart-Code recebe
`debuggerType: 'Flutter'` explicitamente (ele trata programas em `.dart_tool/` como Dart CLI).

## Consequências
* Zero alteração no código do usuário; release compila `lib/main.dart` → designer não pode estar no binário.
* `kDebugMode` (constante) protege `ensureInitialized`/registro de extensions mesmo se alguém compilar o
  entrypoint em release.
* Apps que criam outro binding antes do `main` (raro) ou usam `runWidget` multi-view não recebem overlay
  (log explica). `.dart_tool` é recriado por `flutter clean`: a extensão regenera o entrypoint a cada sessão.
