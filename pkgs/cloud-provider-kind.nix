{ cloud-provider-kind, fetchFromGitHub }:

cloud-provider-kind.overrideAttrs (
  finalAttrs: _previousAttrs: {
    version = "0.12.0";

    src = fetchFromGitHub {
      owner = "kubernetes-sigs";
      repo = "cloud-provider-kind";
      tag = "v${finalAttrs.version}";
      hash = "sha256-BpSLSMHq1MOf4VR6TLtAxaEm+r6Yv3DFe7IfCOa5ExE=";
    };

    vendorHash = "sha256-YVhi8zG5nl5mkieuSAemsbok4xHcUPmFrobtgv1y4kc=";
  }
)
