/// Built-in state recipes: none. State management is inferred from the
/// dependencies' APIs (see `InferredState`); recipes are an optional way for
/// the project's (or a package's) `flutter_designer.yaml` to add or correct
/// behavior — overriding by `id`, or disabling with `enabled: false`.
///
/// Template placeholders: `{context}` / `{ref}` (handles in scope), `{T}`
/// (subject type), `{V}` (subject variable), `{x}` (subject expression in
/// scope), `{subject}` (whichever applies), `{name}`, `{value}` (variable
/// introduced by `wrap`), `{call}` (method invocation), `{event}`,
/// `$child` (the bound widget, in `wrap`), plus `@{Name|import}` and
/// `@use{Name|import}`.
const String builtinRecipesYaml = '''
state: []
''';
