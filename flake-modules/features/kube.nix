{ ... }:

{
  flake.modules.homeManager.kube =
    { pkgs, lib, ... }:

    {
      home.packages =
        with pkgs;
        [
          cloud-provider-kind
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
