# Requisitos — Descoberta automática e Component Designer (complemento ao prompt mestre)

> Texto do pedido, registrado como requisito vigente. As seções (§1–§68) são citadas por ADRs, testes e pelo registro de limitações.

Este prompt é um **complemento obrigatório ao prompt mestre do Flutter Visual Designer**. Considere tudo o que já foi definido anteriormente como requisito vigente e acrescente integralmente os requisitos abaixo.

Quero evoluir o Flutter Designer para que ele não dependa exclusivamente da aplicação completa em execução.

O sistema precisa ser capaz de entender o projeto Flutter, descobrir automaticamente seus componentes e executar **uma classe visual isoladamente**, de forma semelhante a um preview, sandbox, component playground ou story, mas sem exigir que o programador crie manualmente uma página de demonstração para cada componente.

A filosofia deve ser:

**qualquer widget visual do projeto deve poder se transformar automaticamente em uma unidade visualizável, editável, testável e depurável pelo Flutter Designer.**

---

# 1. DESCOBERTA AUTOMÁTICA DE DEPENDÊNCIAS DO `pubspec.yaml`

Sempre que uma dependência Flutter/Dart for:

- adicionada;
- removida;
- atualizada;

no:

`pubspec.yaml`

o Flutter Designer deve perceber automaticamente.

Não quero que o desenvolvedor tenha que cadastrar manualmente cada biblioteca dentro do Designer.

O sistema deve:

`pubspec.yaml`
↓
detectar alteração
↓
executar/reagir ao package resolution
↓
identificar packages disponíveis
↓
analisar suas APIs quando apropriado
↓
identificar componentes utilizáveis
↓
atualizar o Widget Registry
↓
atualizar automaticamente a Palette

Por exemplo:

```yaml
dependencies:
  flutter:
    sdk: flutter

  syncfusion_flutter_charts: ^...
  flutter_map: ^...
  fl_chart: ^...
```

Depois de `pub get`/resolução das dependências, o Designer deverá ser capaz de reconhecer que esses packages estão disponíveis.

A Palette poderá passar automaticamente de:

```text
Flutter SDK
Material
Cupertino
Project
```

para algo como:

```text
Flutter SDK
Material
Cupertino

Packages
 ├─ syncfusion_flutter_charts
 ├─ flutter_map
 └─ fl_chart

Project Components
```

Não quero exigir reinicialização manual da extensão sempre que possível.

Use file watchers, Analysis Server, package config ou mecanismo apropriado para detectar essas mudanças.

---

# 2. NÃO BASTA DETECTAR O PACKAGE

Não considere um package simplesmente como uma lista de classes.

O sistema deverá analisar quais elementos têm potencial de uso visual.

Deverá distinguir:

- Widgets;
- classes de configuração;
- models;
- services;
- enums;
- controllers;
- helpers;
- painters;
- themes;
- delegates;
- render objects;
- classes abstratas.

A Palette não deve ficar cheia de objetos irrelevantes.

Utilize análise semântica.

---

# 3. DESCOBERTA AUTOMÁTICA DE WIDGETS

Um requisito central é:

**sempre que surgir no projeto uma nova classe que represente um widget Flutter, ela deverá ser automaticamente identificada pelo Flutter Designer.**

Principalmente classes que herdem de:

```dart
StatelessWidget
```

ou:

```dart
StatefulWidget
```

Por exemplo:

```dart
class ClienteCard extends StatelessWidget {
  const ClienteCard({
    super.key,
    required this.cliente,
  });

  final Cliente cliente;

  @override
  Widget build(BuildContext context) {
    ...
  }
}
```

Assim que essa classe existir e estiver semanticamente válida, quero que apareça automaticamente em:

```text
Project Components

ClienteCard
```

Sem cadastro manual.

Outro exemplo:

```dart
class LoginPage extends StatefulWidget {
   ...
}
```

automaticamente:

```text
Project Components

ClienteCard
LoginPage
```

---

# 4. NÃO SE LIMITAR A HERANÇA DIRETA

A análise deve considerar também herança indireta.

Por exemplo:

```dart
abstract class BaseCard extends StatelessWidget {
  ...
}

class ClienteCard extends BaseCard {
  ...
}
```

`ClienteCard` continua sendo visualmente um Widget.

Da mesma forma, considerar adequadamente classes derivadas de outras classes que, em última instância, pertençam à hierarquia Flutter apropriada.

Utilize resolução semântica do Analyzer e não apenas comparação textual:

```text
extends StatelessWidget
```

---

# 5. OUTRAS CATEGORIAS DE WIDGETS

Inicialmente o foco pode ficar em:

```dart
StatelessWidget
StatefulWidget
```

mas a arquitetura deve estar preparada para compreender outras hierarquias relevantes:

```dart
InheritedWidget
ProxyWidget
ParentDataWidget
RenderObjectWidget
LeafRenderObjectWidget
SingleChildRenderObjectWidget
MultiChildRenderObjectWidget
```

Não significa que todos tenham que aparecer como componentes arrastáveis.

O sistema deverá classificar:

```text
visual component
structural widget
layout widget
infrastructure widget
advanced widget
not suitable for palette
```

---

# 6. DESCOBERTA INCREMENTAL

Não quero que toda alteração de um `.dart` faça o Designer analisar o projeto inteiro novamente.

Implemente análise incremental.

Quando for criada:

```text
cliente_card.dart
```

o sistema deve analisar prioritariamente:

```text
cliente_card.dart
```

e dependências afetadas.

Quando `ClienteCard` surgir:

```text
Widget Registry
      +
ClienteCard
```

Quando for removido:

```text
Widget Registry
      -
ClienteCard
```

Quando o construtor mudar, atualizar suas propriedades.

---

# 7. WATCHER DO PROJETO

O Designer deverá acompanhar alterações relevantes em:

```text
pubspec.yaml
pubspec.lock
.dart_tool/package_config.json
lib/**/*.dart
assets
fonts
```

Quando apropriado.

Não implementar polling agressivo.

Preferir:

- file system watchers;
- eventos do VS Code;
- Analysis Server;
- LSP;
- Flutter tooling.

---

# 8. ÍNDICE DE COMPONENTES

Criar internamente um índice do projeto.

Conceitualmente:

```text
ProjectWidgetIndex

ClienteCard
 ├─ source
 ├─ class
 ├─ constructors
 ├─ properties
 ├─ required arguments
 ├─ source location
 ├─ dependency graph
 └─ previewability

LoginPage
 ├─ ...
```

Esse índice deverá alimentar:

- Palette;
- busca;
- preview;
- execution sandbox;
- drag-and-drop;
- Property Editor.

---

# 9. COMPONENT SEARCH

Se o projeto possuir centenas de widgets, a Palette precisa permitir:

```text
Search components...
```

Pesquisar por:

- nome;
- package;
- arquivo;
- categoria.

Exemplo:

```text
cliente
```

retorna:

```text
ClienteCard
ClienteTile
ClienteForm
ClienteDialog
ClienteDetailsPage
```

---

# 10. CONCEITO DE "RUN COMPONENT"

Quero acrescentar uma capacidade extremamente importante.

Não quero ser obrigado a:

1. iniciar o aplicativo inteiro;
2. passar pelo Splash Screen;
3. fazer login;
4. abrir menu;
5. navegar;
6. abrir submenu;
7. chegar na tela desejada;

simplesmente para editar/testar aquela tela.

O Flutter Designer deverá permitir:

**executar apenas aquele componente.**

Exemplo:

```text
ClienteCard
```

clicar:

```text
▶ Run Component
```

e o Designer inicia uma sessão Flutter contendo diretamente:

```dart
ClienteCard(...)
```

Da mesma forma:

```text
LoginPage
```

clicar:

```text
▶ Preview
```

e ver diretamente `LoginPage`.

---

# 11. EXECUÇÃO ISOLADA

Esse recurso deve ser tratado como um subsistema real.

Nome conceitual:

```text
Component Sandbox
```

ou:

```text
Isolated Widget Runner
```

ou:

```text
Designer Preview Host
```

Escolha um nome arquitetural adequado.

A ideia é:

```text
Widget do projeto
       ↓
Preview Analyzer
       ↓
geração/configuração de host
       ↓
Flutter runtime
       ↓
widget isolado
```

O código original do usuário não deve ser modificado desnecessariamente apenas para criar esse preview.

---

# 12. HOST DE PREVIEW

Internamente poderá existir algo equivalente a:

```dart
void main() {
  runApp(
    MaterialApp(
      home: Scaffold(
        body: ClienteCard(...),
      ),
    ),
  );
}
```

MAS isso é apenas um exemplo conceitual.

Projete um host robusto.

O usuário não deve precisar criar esse `main()` manualmente.

O Flutter Designer deverá criar ou controlar esse ambiente automaticamente.

---

# 13. NÃO POLUIR O PROJETO

Evite criar dezenas de arquivos como:

```text
cliente_card_preview.dart
login_page_preview.dart
produto_card_preview.dart
```

dentro de `lib/`.

O sistema deve preferir infraestrutura temporária/controlada pelo Designer.

Por exemplo:

```text
.dart_tool/flutter_designer/
```

ou outra área adequada.

Não tome esse caminho literalmente sem avaliar as regras do Flutter tooling.

Escolha uma solução tecnicamente correta.

---

# 14. PREVIEW DE UMA CLASSE DIRETAMENTE DO EDITOR

No VS Code, quando o cursor estiver em:

```dart
class ClienteCard extends StatelessWidget {
```

quero comandos como:

```text
▶ Run Component
✎ Open in Designer
👁 Preview Component
🐞 Debug Component
```

Isso pode aparecer através de:

- CodeLens;
- context menu;
- editor title actions;
- Command Palette.

Por exemplo:

```dart
▶ Preview   ✎ Design   🐞 Debug

class ClienteCard extends StatelessWidget {
```

---

# 15. NÃO EXECUTAR A APLICAÇÃO INTEIRA

Quando o usuário escolher:

```text
Run Component
```

não iniciar automaticamente o `main.dart` tradicional.

Iniciar o host de preview daquele componente.

Portanto teremos dois modos distintos:

```text
Application Session
```

e:

```text
Component Session
```

Application Session:

executa a aplicação normalmente.

Component Session:

executa apenas o componente selecionado.

---

# 16. COMPONENT SESSION DEVE POSSUIR DESIGN MODE

Muito importante:

a execução isolada não é apenas visualização.

Ela deve possuir as mesmas capacidades do Designer.

Por exemplo:

```text
ClienteCard
```

executado isoladamente.

Então:

```text
RUN | DESIGN
```

No DESIGN:

- selecionar widgets internos;
- alterar propriedades;
- inserir elementos;
- remover;
- reorganizar;
- abrir source;
- hot reload.

Ou seja:

```text
Component Sandbox
       +
Visual Designer
```

---

# 17. DEBUG ISOLADO

Além de:

```text
Run Component
```

quero:

```text
Debug Component
```

Isso permitirá colocar breakpoint dentro:

```dart
class ClienteCard ...
```

ou:

```dart
Widget build(BuildContext context)
```

e executar apenas o ambiente necessário para reproduzir aquele componente.

Isso reduz drasticamente o ciclo de desenvolvimento.

---

# 18. HOT RELOAD DO COMPONENTE

Durante Component Session:

alterar:

```text
ClienteCard
```

↓  

save

↓  

hot reload

↓  

apenas sessão daquele componente atualiza.

Não será necessário recompilar e navegar pelo aplicativo inteiro.

---

# 19. PARÂMETROS REQUIRED

A grande dificuldade da execução isolada será:

```dart
class ClienteCard extends StatelessWidget {
  const ClienteCard({
    required this.cliente,
    required this.onTap,
  });
}
```

Não podemos simplesmente gerar:

```dart
ClienteCard()
```

porque não compila.

Portanto o Preview Engine precisa analisar o construtor.

Exemplo:

```text
ClienteCard

Required Preview Properties

cliente: Cliente
onTap: VoidCallback
```

E determinar como fornecer valores.

---

# 20. GERAÇÃO DE VALORES DE PREVIEW

Criar um sistema:

```text
Preview Value Providers
```

Ele será responsável por fornecer valores de design para tipos conhecidos.

Exemplos:

```text
String     → "Sample Text"
int        → 0
double     → 0.0
bool       → false
VoidCallback → () {}
Color      → valor adequado
IconData   → Icons.star
```

Para classes customizadas, não tentar inventar qualquer coisa arbitrariamente.

---

# 21. MODELOS CUSTOMIZADOS

Exemplo:

```dart
class Cliente {
  final int id;
  final String nome;
}
```

e:

```dart
ClienteCard(
  cliente: ???,
)
```

O sistema poderá tentar analisar construtores simples.

Exemplo:

```dart
Cliente(
  id: 1,
  nome: 'Cliente de exemplo',
)
```

Mas isso precisa ser feito de maneira controlada.

---

# 22. DESIGN-TIME FACTORIES

Criar uma maneira explícita de informar ao Designer como criar objetos complexos.

Algo conceitualmente parecido com:

```dart
@DesignerFactory()
Cliente createPreviewCliente() {
  return Cliente(
    id: 1,
    nome: 'João Silva',
  );
}
```

ou:

```dart
@DesignerPreview(...)
```

ou outro mecanismo melhor.

Não fique preso à sintaxe.

A ideia é permitir:

```text
Runtime Data
```

diferente de:

```text
Design-Time Data
```

---

# 23. PREVIEW CONFIGURATION

Para componentes complexos, poder existir configuração de preview.

Por exemplo:

```text
ClienteCard

Preview: João
Preview: Maria
Preview: Cliente sem foto
Preview: Nome longo
```

Isso futuramente permite testar diferentes estados do componente.

---

# 24. VÁRIOS PREVIEWS PARA A MESMA CLASSE

Uma mesma classe poderá ter diversos cenários.

Exemplo:

```text
ClienteCard
 ├─ Default
 ├─ Sem foto
 ├─ Nome longo
 ├─ Disabled
 └─ Loading
```

A arquitetura deve estar preparada para isso.

---

# 25. EXECUÇÃO DE TELA COMPLETA

Se o widget for:

```dart
class LoginPage extends StatefulWidget
```

provavelmente ele já representa uma tela.

Nesse caso o Preview Host poderá renderizá-lo como:

```text
MaterialApp
 └ LoginPage
```

sem necessariamente adicionar Scaffold extra.

Detectar isso quando possível ou permitir configuração.

---

# 26. CONTEXTO FLUTTER NECESSÁRIO

Muitos widgets dependem de contexto.

Exemplo:

```dart
Theme.of(context)
MediaQuery.of(context)
Navigator.of(context)
Localizations.of(context)
```

O Component Sandbox deve fornecer um ambiente Flutter suficientemente completo.

Exemplo conceitual:

```text
MaterialApp
Theme
MediaQuery
Localizations
Navigator
Directionality
Scaffold
```

quando necessário.

Não limitar o sandbox a:

```dart
runApp(widget)
```

pois muitos widgets falhariam.

---

# 27. MATERIAL / CUPERTINO CONTEXT

Detectar quando possível se o widget utiliza:

```text
Material
Cupertino
```

e disponibilizar host adequado.

Também permitir selecionar manualmente:

```text
Preview Environment

○ Material
○ Cupertino
○ Minimal
○ Application Context
```

---

# 28. APPLICATION CONTEXT

Alguns widgets dependerão fortemente da aplicação.

Por exemplo:

```dart
Provider
Riverpod
BlocProvider
RepositoryProvider
GetMaterialApp
```

Nesses casos poder haver um modo:

```text
Preview with Application Context
```

que reutiliza parte da inicialização real do projeto.

Mas isso deve ser opcional.

O objetivo principal continua sendo permitir isolamento.

---

# 29. PROVIDERS E DEPENDÊNCIAS

Se durante preview surgir:

```text
ProviderNotFoundException
```

o Designer não deve simplesmente exibir tela quebrada.

Ele deve diagnosticar:

```text
ClienteCard requires:
ClienteRepository
AuthProvider
ThemeController
```

quando for possível inferir.

Mostrar ferramentas para configurar o Preview Environment.

---

# 30. PREVIEW WRAPPERS

Permitir declarar wrappers de design.

Exemplo conceitual:

```dart
@DesignerWrapper(
  builder: buildAppDependencies,
)
```

que poderia produzir:

```dart
ProviderScope(
  child: MultiBlocProvider(
    providers: [...],
    child: widget,
  ),
)
```

Assim um componente isolado poderá receber o ambiente necessário.

---

# 31. NÃO EXIGIR QUE O PROGRAMADOR MUDE O CÓDIGO NORMAL

Annotations e configurações específicas devem ser opcionais.

O Designer deve tentar funcionar automaticamente primeiro.

Escala de estratégia:

```text
1. Auto-discovery
2. Auto-generated preview values
3. Project preview configuration
4. Explicit preview metadata
5. User configuration
```

Só exigir intervenção quando realmente necessária.

---

# 32. PREVIEW DE WIDGETS DE PACKAGES

A mesma capacidade deve funcionar para widgets vindos de bibliotecas externas.

Por exemplo:

```text
SfCartesianChart
```

clicar:

```text
Preview
```

O sistema deve usar:

- metadata do Widget Registry;
- defaults;
- exemplo de preview;
- design-time data;

para instanciar o componente quando possível.

---

# 33. NOVA BIBLIOTECA = NOVAS POSSIBILIDADES

Fluxo esperado:

o desenvolvedor adiciona:

```yaml
dependencies:
  algum_package_ui: ^1.0.0
```

executa/resolução automática do package.

Designer detecta.

Analisa package.

Encontra:

```dart
FancyButton
FancyCard
FancySlider
```

Atualiza:

```text
Packages
 └ algum_package_ui
    ├ FancyButton
    ├ FancyCard
    └ FancySlider
```

Sem configuração manual quando as classes puderem ser interpretadas automaticamente.

---

# 34. PREVIEW ICON / THUMBNAIL

Para cada widget identificado automaticamente, o Designer poderá produzir miniatura usando o próprio Flutter.

Não desenhar manualmente um ícone representando o componente.

Quando viável:

```text
FancyCard

[preview real]
```

A miniatura poderá ser cacheada.

---

# 35. INDEXAÇÃO NÃO DEVE EXECUTAR CÓDIGO ARBITRÁRIO

Muito importante para segurança e estabilidade:

o processo de descoberta de widgets não deve precisar executar arbitrariamente cada classe encontrada.

A descoberta deve preferir análise estática.

Executar código apenas dentro do Preview Runtime controlado quando o usuário solicitar preview ou quando for seguro.

---

# 36. ISOLAMENTO DE ERROS

Se:

```text
WidgetA
```

falhar no preview, isso não deve derrubar:

```text
WidgetB
```

nem toda a extensão.

O Component Sandbox deve possuir isolamento adequado.

---

# 37. ERRO VISUAL DO PREVIEW

Se um widget lançar exceção:

mostrar dentro da superfície:

```text
Preview failed

Missing Provider<ClienteRepository>
```

e disponibilizar:

```text
View Stack Trace
Open Source
Configure Preview
Retry
```

---

# 38. TESTE DE VÁRIOS TAMANHOS

O Component Runner deve permitir testar imediatamente:

```text
Phone
Tablet
Desktop

Portrait
Landscape

Custom Size
```

Isso é particularmente importante porque agora não precisamos navegar por toda a aplicação para testar o componente.

---

# 39. TESTE DE THEME

Na mesma sessão isolada:

```text
Light
Dark
Application Theme
Custom Theme
```

---

# 40. TESTE DE TEXT SCALE

Permitir:

```text
100%
125%
150%
200%
```

para detectar problemas de acessibilidade/layout.

---

# 41. LOCALE

Futuramente permitir:

```text
pt_BR
en_US
es_ES
```

para testar internacionalização.

---

# 42. INSPECTOR NO COMPONENT SANDBOX

Tudo que existe no Inspector normal deve continuar disponível.

Exemplo:

```text
ClienteCard
  └ Card
      └ Row
          ├ CircleAvatar
          └ Column
              ├ Text
              └ Text
```

Selecionar qualquer elemento e editar.

---

# 43. EDITAR A CLASSE ORIGINAL

Mesmo que a execução esteja acontecendo em um host temporário:

ao editar:

```text
Text
```

dentro do `ClienteCard`, a alteração deverá ocorrer no:

```text
cliente_card.dart
```

original.

Nunca editar apenas uma cópia temporária do componente.

O host de preview é temporário.

O source original continua sendo a verdade.

---

# 44. FOCUSED DEVELOPMENT

Essa funcionalidade deverá possibilitar uma nova forma de trabalho.

Em vez de:

```text
RUN APP
↓
login
↓
menu
↓
clientes
↓
detalhes
↓
editar ClienteCard
```

o desenvolvedor simplesmente faz:

```text
cliente_card.dart
↓
Run Component
↓
Design
```

e trabalha diretamente no componente.

Esse é um objetivo fundamental.

---

# 45. COMPONENT-DRIVEN DEVELOPMENT

Considere essa arquitetura como suporte natural para:

**Component-Driven Development.**

Cada widget pode ser:

- desenvolvido;
- visualizado;
- testado;
- depurado;

independentemente.

Mas sem forçar o usuário a adotar uma ferramenta externa ou estrutura paralela ao Flutter.

---

# 46. RELAÇÃO COM WIDGET PREVIEWER

Investigue profundamente os recursos atuais do Flutter Widget Previewer.

Não recrie sem necessidade algo que o Flutter já consiga fazer oficialmente.

Analise quais partes podem ser:

- integradas;
- chamadas;
- reutilizadas;
- estendidas.

Mas não limite o projeto ao que o Previewer oferece atualmente.

Nosso objetivo é unir:

```text
Preview
+
Inspector
+
Visual Editing
+
AST Editing
+
Debugging
```

---

# 47. RELAÇÃO COM TESTES

Futuramente, um cenário criado para preview poderá também ajudar na geração de:

```text
widget tests
golden tests
```

Por exemplo:

```text
ClienteCard / Nome longo
```

poderá virar cenário reutilizável de teste.

Planeje a arquitetura para não impedir essa evolução.

---

# 48. EXECUTAR SUBÁRVORE

Quero avaliar também uma funcionalidade ainda mais poderosa.

Não apenas executar uma classe inteira.

Se eu selecionar dentro do código:

```dart
Card(
  child: ...
)
```

o Designer poderá eventualmente oferecer:

```text
Preview Selection
```

e criar um preview daquela expressão/widget/subárvore.

Isso pode ficar para etapa posterior, mas a arquitetura deve considerar essa possibilidade.

---

# 49. PREVIEW DO MÉTODO BUILDER

Da mesma forma, considerar futuramente funções que retornem Widget:

```dart
Widget buildHeader() {
  return Row(...);
}
```

Poder oferecer:

```text
Preview buildHeader()
```

quando for possível construir corretamente o contexto.

Não precisa fazer isso no primeiro MVP.

---

# 50. COMPONENT GRAPH

Como o Designer já estará indexando widgets, futuramente poderá saber:

```text
LoginPage
 ├ Logo
 ├ LoginForm
 │ ├ CustomTextField
 │ └ PrimaryButton
```

Isso cria um grafo de componentes do projeto.

Pode ser utilizado para:

- navegação;
- busca;
- dependências;
- impacto de alterações;
- previews;
- refactoring.

Planejar a indexação de forma que esse conhecimento possa ser aproveitado.

---

# 51. FAVORITOS E RECENTES

Em projetos grandes, permitir:

```text
Recent Components
Favorites
```

para acessar rapidamente componentes em desenvolvimento.

---

# 52. DETECÇÃO EM TEMPO REAL

Fluxo desejado:

Crio:

```dart
class MeuNovoBotao extends StatelessWidget {
```

termino o código.

Em pouco tempo, sem cadastro manual:

```text
Project Components
 └ MeuNovoBotao
```

Clico:

```text
Preview
```

e ele aparece.

Isso deve ser uma experiência natural.

---

# 53. ALTERAÇÃO DE CONSTRUTOR

Se:

```dart
MeuNovoBotao({
  required this.text,
})
```

mudar para:

```dart
MeuNovoBotao({
  required this.text,
  required this.color,
})
```

o Registry deverá ser atualizado automaticamente.

O Property Editor e o Preview Engine também.

---

# 54. RENOMEAR CLASSE

Se:

```text
ClienteCard
```

for refatorado para:

```text
CustomerCard
```

o índice deverá acompanhar através da análise do projeto.

Não ficar com registros mortos.

---

# 55. EXCLUSÃO

Se o arquivo for excluído, remover o componente da Palette.

---

# 56. PACKAGES LOCAIS E MONOREPO

Suportar também:

```yaml
dependencies:
  minha_ui:
    path: ../minha_ui
```

e arquiteturas:

```text
packages/
  design_system/
  app/
  shared/
```

Muito importante para projetos Flutter profissionais.

Alterações no package local deverão refletir no Designer.

---

# 57. WORKSPACE COM MÚLTIPLOS PACKAGES

Não assumir que sempre existe apenas um único package Flutter aberto.

Considerar VS Code Workspace contendo:

```text
app_mobile
design_system
shared_components
```

A Palette poderá indicar origem:

```text
Project

app_mobile

Workspace Packages

design_system
shared_components
```

---

# 58. PACKAGE DE DESIGN SYSTEM

Um caso especialmente importante:

```text
design_system
```

contendo:

```text
PrimaryButton
SecondaryButton
AppTextField
AppCard
AppDialog
```

Ao adicionar esse package como dependência, quero que o Flutter Designer automaticamente passe a tratá-lo praticamente como uma biblioteca nativa de componentes do projeto.

---

# 59. CACHE DO REGISTRY

Não reprocessar todos os packages em cada inicialização sem necessidade.

Criar cache invalidável baseado em:

- package version;
- source hash;
- dependency changes;
- Flutter/Dart version.

---

# 60. ORDEM DE PRIORIDADE DA IMPLEMENTAÇÃO

Acrescente ao roadmap anterior uma fase específica.

## FASE — AUTO DISCOVERY

Implementar:

1. monitoramento do `pubspec.yaml`;
2. integração com package resolution;
3. indexação de classes Flutter;
4. reconhecimento de `StatelessWidget`;
5. reconhecimento de `StatefulWidget`;
6. herança indireta;
7. Project Component Registry;
8. atualização automática da Palette;
9. detecção incremental.

Depois:

## FASE — COMPONENT RUNNER

Implementar:

1. selecionar classe;
2. gerar/configurar Preview Host;
3. executar somente essa classe;
4. fornecer contexto Material;
5. resolver argumentos simples;
6. mostrar erros de argumentos complexos;
7. hot reload;
8. Design Mode;
9. Inspector;
10. Property Editor;
11. Debug Component.

---

# 61. CRITÉRIO DE ACEITAÇÃO — AUTO DISCOVERY

Não considerar concluído enquanto o seguinte não funcionar:

1. Projeto Flutter aberto.

2. Crio:

```dart
class TestCard extends StatelessWidget {
  const TestCard({super.key});

  @override
  Widget build(BuildContext context) {
    return const Card(
      child: Text('Teste'),
    );
  }
}
```

3. Salvo.

4. Sem cadastrar manualmente, aparece:

```text
Project Components
 └ TestCard
```

5. Seleciono `TestCard`.

6. Designer conhece:

```text
source file
constructor
properties
inheritance
```

7. Excluo a classe.

8. Ela desaparece automaticamente do registry.

---

# 62. CRITÉRIO DE ACEITAÇÃO — COMPONENT RUNNER

O recurso não estará concluído enquanto não for possível:

abrir:

```text
test_card.dart
```

clicar:

```text
▶ Run Component
```

e ver diretamente:

```text
TestCard
```

sem executar o fluxo normal do aplicativo.

Depois:

ativar:

```text
DESIGN
```

clicar no:

```text
Text('Teste')
```

alterar para:

```text
Text('Novo teste')
```

o Designer altera:

```text
test_card.dart
```

executa hot reload

e a sessão isolada mostra:

```text
Novo teste
```

Em seguida:

```text
RUN
```

e o componente funciona normalmente.

Esse ciclo precisa ser real e ponta a ponta.

---

# 63. CRITÉRIO DE ACEITAÇÃO — DEPENDÊNCIA EXTERNA

Teste adicional obrigatório:

adicionar uma biblioteca Flutter visual ao:

```text
pubspec.yaml
```

executar package resolution.

O Designer deve detectar a mudança.

Os widgets relevantes da biblioteca devem entrar no Registry quando tecnicamente detectáveis.

A Palette deve refletir a nova biblioteca automaticamente.

Ao remover a dependência, a Palette deverá ser atualizada novamente.

---

# 64. NÃO CONFUNDIR DUAS FUNCIONALIDADES

Existirão dois conceitos diferentes e complementares:

### Full Application Designer

Executa:

```text
main.dart
```

e permite editar a aplicação real enquanto ela funciona.

### Component Designer

Executa:

```text
Widget X
```

isoladamente.

Os dois devem utilizar a mesma infraestrutura:

```text
Widget Registry
Code Engine
AST Engine
Inspector
Property Editor
Designer Protocol
Selection Engine
Hot Reload
```

Não crie duas implementações independentes.

---

# 65. VISÃO ARQUITETURAL ATUALIZADA

A arquitetura global passa conceitualmente a possuir:

```text
                 VS CODE
                    │
         ┌──────────┴──────────┐
         │                     │
   Widget Registry       Designer UI
         │                     │
         └──────────┬──────────┘
                    │
              Code Engine
                    │
                 AST/Dart
                    │
          Designer Protocol
                    │
        ┌───────────┴───────────┐
        │                       │
Application Runtime      Component Sandbox
        │                       │
     main.dart              Widget isolado
        │                       │
        └───────────┬───────────┘
                    │
            Flutter Runtime
                    │
              Inspector
                    │
             Hot Reload
```

---

# 66. O CONCEITO FUNDAMENTAL

O Flutter Designer não deve pensar apenas:

> "Eu desenho telas."

Ele deverá pensar:

> "Eu entendo componentes Flutter."

Toda classe visual do projeto pode se tornar uma unidade de trabalho.

A aplicação completa é apenas uma composição desses componentes.

Assim podemos editar:

```text
App inteira
```

ou:

```text
uma tela
```

ou:

```text
um card
```

ou:

```text
um botão customizado
```

sem mudar o paradigma da ferramenta.

---

# 67. RESULTADO QUE EU ESPERO

Quero chegar à seguinte experiência.

Estou programando:

```dart
class ProdutoCard extends StatelessWidget {
...
}
```

Acabei de criar a classe.

Automaticamente aparece:

```text
Flutter Designer

Project Components

ProdutoCard
```

Na própria classe aparece:

```text
▶ Preview
✎ Design
🐞 Debug
```

Clico:

```text
✎ Design
```

O Flutter inicia somente o ambiente necessário.

Aparece `ProdutoCard`.

Eu seleciono elementos internos.

Arrasto widgets.

Altero propriedades.

O código original muda.

Hot reload acontece.

Eu testo o componente.

Coloco breakpoint.

Depuro.

Tudo isso sem abrir a aplicação inteira e sem navegar até a tela onde `ProdutoCard` é utilizado.

Depois, quando quero verificar o contexto completo, executo:

```text
Full Application
```

e vejo o mesmo componente dentro do aplicativo real.

---

# 68. ESSA FUNCIONALIDADE DEVE SER TRATADA COMO PARTE CENTRAL DO PRODUTO

Não implemente isso como um pequeno "preview opcional" improvisado.

A capacidade de:

**descobrir automaticamente componentes + executar componente isoladamente**

deve ser considerada uma das funcionalidades estruturais do Flutter Designer.

Ela permitirá que a ferramenta seja não apenas um equivalente ao Qt Designer, mas uma experiência de desenvolvimento Flutter mais integrada, rápida e orientada a componentes.

O ciclo que queremos alcançar é:

```text
CRIAR CLASSE WIDGET
        ↓
AUTO DISCOVERY
        ↓
APARECE NO DESIGNER
        ↓
RUN COMPONENT
        ↓
DESIGN
        ↓
EDITAR DART REAL
        ↓
HOT RELOAD
        ↓
TESTAR
        ↓
DEBUG
```

sem obrigar o desenvolvedor a executar e navegar por toda a aplicação.

Implemente essa arquitetura compartilhando o máximo possível da infraestrutura já definida no prompt principal.

Não faça um segundo designer separado.

Não crie renderer falso.

Não crie cópia permanente do código.

Não faça cadastro manual obrigatório de widgets.

Não dependa apenas de reconhecimento textual de classes.

Use análise semântica real.

E mantenha sempre o princípio fundamental:

**Dart continua sendo a fonte da verdade e Flutter continua sendo o renderer real.**