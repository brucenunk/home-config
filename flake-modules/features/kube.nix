{ ... }:

{
  flake.modules.homeManager.kube =
    { pkgs, lib, ... }:

    {
      home.packages =
        with pkgs;
        [
          # TODO(bump-nix): Remove this override once nixpkgs ships cloud-provider-kind >= 0.12.0.
          (pkgs.callPackage ../../pkgs/cloud-provider-kind.nix { })
          clusterctl
          kind
          kargo
          kubectl
          kubectx
          kubernetes-helm
          kustomize_4

          # Provides envsubst.
          gettext

          # Useful for controller development and cluster operations.
          kubebuilder
          kubernetes-controller-tools
          stern

          cilium-cli
          cmctl
          egctl
          hubble
        ]
        ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
          nerdctl
        ];
    };
}
