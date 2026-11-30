# Limitações e problemas conhecidos

## Ambiente / toolchain (não são do designer)

### Impeller sem fallback de software (Flutter 3.50, Windows)
Em máquinas sem dispositivo D3D11 (ex.: algumas sessões RDP/VM) o app desktop aborta com
`Could not create D3D11 device` / `Impeller backend does not support software rendering`.
**Contorno:** `"flutterDesigner.extraRunArgs": ["--no-enable-impeller"]` (Skia tem fallback de software).
A extensão detecta a mensagem e oferece aplicar isso com um clique.

### Corrida no build nativo Windows (`error C1083 … cpp_client_wrapper`)
Quando o hash de build muda, o `unpack_windows` pode concorrer com a compilação paralela do MSBuild. Ocorre
também com `flutter run` comum, sem o designer. **Contorno:** tentar de novo (a extensão oferece "Retry";
o harness E2E faz retry automático). Se persistir: `flutter clean`.

## Funcionalidade (designer)

* Mover widget para um pai declarado em **outro arquivo** não é suportado (recusado com mensagem).
* Valores compostos: até 2 níveis de aninhamento no painel; `copyWith` só no último nível do caminho.
* Previews da paleta são gerados ao iniciar a sessão; widgets novos do projeto aparecem após
  "Refresh Palette Previews" (regenera + hot reload). Itens sem tamanho visível não têm imagem.
* Colar código que referencia membros locais (variáveis/métodos da classe de origem) é rejeitado pela
  validação — o designer não inventa essas declarações.
* "Extract as Widget…" depende do Dart-Code (Analysis Server) para pedir o nome e aplicar o refactoring.
* Nós dentro de `for`/spread/`if-else`: propriedades editáveis (template), mas excluir/duplicar são
  recusados — edite o construto no código.
* Apps iniciados sem o entrypoint do designer funcionam em **modo básico** (Flutter Inspector): sem
  overlay próprio, inserção por clique no app, arrastar para mover, atalhos de teclado no app,
  multi-seleção, viewport, previews da paleta e inspetor de tema. Para tudo isso, use "Start Design
  Session". No modo básico, uma edição salva com o hot-reload-on-save do Dart-Code ativo pode gerar dois
  reloads (o modo básico não recebe eventos de reassemble do app).
* O `.vsix` (`npm run package`) inclui o engine AOT e uma cópia do runtime; ao habilitar um projeto, a
  dependência `path:` aponta para essa cópia (muda a cada versão da extensão) até o runtime ser publicado.
* A extensão é publicada sem licença definida (`--skip-license`): escolha a licença do projeto.
* Brilho escuro no viewport só muda o visual de apps que definem `darkTheme` (com `ThemeMode.system`);
  o inspetor de tema é somente leitura; alternar M2/M3 ao vivo não é possível sem alterar o código.
* Rotas são descobertas sintaticamente (literais em `routes:` e `GoRoute(path:)`); rotas montadas
  dinamicamente não aparecem (é possível digitar o caminho).
* Conversões de widget mantêm todos os argumentos; se o destino não aceitar algum, a validação rejeita
  a edição (nada é aplicado).
* Multi-seleção: só propriedades de primeiro nível comuns a todos; eventos/estrutura agem no primário.
* Estados de widget e animações explícitas (AnimationController/Tween): não implementados
  (arquitetura preparada).
* Data binding / state management:
  * Provider só oferece `ChangeNotifier`s do projeto. Um `Provider<T>` de classe comum não é detectado.
  * *Families* do Riverpod não são listadas.
  * Ações de métodos pedem só os parâmetros obrigatórios.
  * GetX e MobX ainda não têm adaptador.
  * Os bindings são procurados até 2 níveis de membros, em tipos do projeto.
* Agentes (MCP):
  * A primeira chamada leva ~20 s (aquecimento do analyzer do segundo processo).
  * `select_widget` e `screenshot` exigem a sessão completa (não o modo básico).
  * As edições do agente não entram no undo do designer, só no do editor e no git.
  * `.mcp.json` e `.cursor/mcp.json` gerados têm caminhos absolutos desta máquina.
* Versões: o mínimo suportado é **Flutter 3.50**. Abaixo disso, "Start Design Session" recusa (o
  runtime exige `flutter >=3.50.0`), e o modo básico conecta com um aviso, sem garantia.
