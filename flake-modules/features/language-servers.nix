{ ... }:

{
  flake.modules.homeManager.language-servers =
    {
      config,
      lib,
      pkgs,
      ...
    }:

    {
      options.brucenunk.homeManager.languageServers.jdtls.launchJdk = lib.mkOption {
        type = lib.types.package;
        default = pkgs.jdk25;
        defaultText = lib.literalExpression "pkgs.jdk25";
        description = "JDK used to launch JDT LS, independent of the Java project toolchains.";
      };

      config = {
        # Keep the Eglot startup policy in config/emacs/my-emacs.org in sync.
        home.packages = with pkgs; [
          bash-language-server
          google-java-format
          (jdt-language-server.override {
            jdk25 = config.brucenunk.homeManager.languageServers.jdtls.launchJdk;
          })
          jsonnet-language-server
          nixd
          prettier
          regal
          starpls
          terraform-ls
          tflint
          typescript-language-server
          yaml-language-server
        ];
      };
    };
}
