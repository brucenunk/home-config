# brucenunk/home-config

James's Home Manager configuration and reusable feature modules.

The flake exports `homeConfigurations."james@wampa"` and modules under
`flake.modules.homeManager`. Consumers opt into each module explicitly and must
provide the shared `llm-agents` package overlay.

Pi consumers can use `lib.pi.modelCatalog.openai` and
`lib.pi.modelCatalog.bedrock` as the `models` lists for their own providers.
The catalog contains model metadata only; each host supplies its provider
names, connection settings and credentials.

## Tools

- [`bazel2eclipse`](pkgs/bazel2eclipse/README.org): generate a JDT LS project from Bazel's Java compile classpath.

## Maintenance

- `flake-modules/features/`: feature implementation and registration.
- `hosts/`: machine composition.
- `config/`: managed assets.
- `pkgs/`: package definitions and source.
