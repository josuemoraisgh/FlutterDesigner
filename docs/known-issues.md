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

Todas as limitações do designer estão no **[registro de limitações](limitations.md)**, com IDs, status e
o caminho provável de cada uma.
