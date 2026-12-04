{ pkgs }:

pkgs.tree-sitter.buildGrammar {
  language = "starlark";
  version = "0.0.0+rev=a453dbf";

  # Match the grammar revision requested by bazel-ts-mode.
  src = pkgs.fetchFromGitHub {
    owner = "tree-sitter-grammars";
    repo = "tree-sitter-starlark";
    rev = "a453dbf3ba433db0e5ec621a38a7e59d72e4dc69";
    hash = "sha256-iBchBq9NE4QqHc8MbWs4YgzUH6EB0W7RCIk07I6Zm+I=";
  };

  meta.homepage = "https://github.com/tree-sitter-grammars/tree-sitter-starlark";
}
