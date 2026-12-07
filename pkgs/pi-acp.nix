{ pkgs, pi }:

(pkgs.llm-agents.pi-acp.override { inherit pi; }).overrideAttrs (old: {
  postPatch = (old.postPatch or "") + ''
    # Let ACP clients truncate the title to fit their own layout.
    substituteInPlace src/acp/translate/prompt.ts \
      --replace-fail "${"return Array.from(normalized).slice(0, 80).join('')"}" "return normalized"
  '';
})