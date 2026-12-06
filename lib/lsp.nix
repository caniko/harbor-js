# JavaScript/TypeScript language servers owned by harbor-js, shared between
# Node/Bun shells (via mkTypescriptLsp) and Harbor's system-level LSP surface.
{
  mkJsLsp = {
    pkgs,
    typescript ? pkgs.typescript-language-server,
    vtsls ? pkgs.vtsls,
    biome ? pkgs.biome,
    oxlint ? pkgs.oxlint,
  }: {
    typescript-language-server = typescript;
    inherit typescript vtsls biome oxlint;
  };
}
