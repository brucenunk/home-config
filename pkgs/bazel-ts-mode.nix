{ epkgs, pkgs }:

epkgs.trivialBuild {
  pname = "bazel-ts-mode";
  version = "0.1.0-unstable-2026-06-05";

  src = pkgs.fetchFromGitHub {
    owner = "malcolmpurvis";
    repo = "bazel-ts-mode";
    rev = "ebe362e67f53aadee505488363092526de214416";
    hash = "sha256-65xiFz3NFzCexofGVt4dHpYgSU/mNY6dElrZpvM2FuU=";
  };

  packageRequires = [ epkgs.bazel ];

  # The optional Combobulate integration is not needed for the major modes.
  postPatch = ''
    rm combobulate-starlark.el
  '';

  meta = {
    description = "Tree-sitter major modes for Bazel files";
    homepage = "https://github.com/malcolmpurvis/bazel-ts-mode";
    license = pkgs.lib.licenses.gpl3Plus;
  };
}
