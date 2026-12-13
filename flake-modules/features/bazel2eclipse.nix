{ mkPkgs, ... }:

{
  perSystem =
    { system, ... }:
    {
      packages.bazel2eclipse = (mkPkgs system).callPackage ../../pkgs/bazel2eclipse { };
    };

  flake.modules.homeManager.bazel2eclipse =
    { pkgs, ... }:
    {
      home.packages = [ (pkgs.callPackage ../../pkgs/bazel2eclipse { }) ];
      programs.git.ignores = [
        ".classpath"
        ".factorypath"
        ".project"
        ".settings/"
      ];
    };
}
