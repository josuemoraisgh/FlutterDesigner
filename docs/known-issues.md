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
* Apps iniciados sem o entrypoint do designer: a extensão detecta e orienta, mas não oferece modo "básico"
  via Inspector.
* O `.vsix` (`npm run package`) inclui o engine AOT e uma cópia do runtime; ao habilitar um projeto, a
  dependência `path:` aponta para essa cópia (muda a cada versão da extensão) até o runtime ser publicado.
* A extensão é publicada sem licença definida (`--skip-license`): escolha a licença do projeto.
* Multi-seleção, temas, viewport, estados, preview isolado, design-time data, navegação e state management:
  fases 2–3 (arquitetura preparada, não implementados).
