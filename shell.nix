{
}:
let
  pkgs = import (fetchTarball "https://nixos.org/channels/nixpkgs-unstable/nixexprs.tar.xz") { };

  # kopiur is not packaged in nixpkgs; fetch the prebuilt release binary.
  # https://github.com/home-operations/kopiur
  kopiurVersion = "0.7.5";
  kopiurPlatforms = {
    x86_64-linux = {
      target = "linux_amd64";
      sha256 = "758b79899a6ab359b46db9131410c6be7eb16e00c2e02975fb3e840e1aa8f6e6";
    };
    aarch64-linux = {
      target = "linux_arm64";
      sha256 = "fae3dfc02be88b0895f8efc5ff6325e6495c64bb4585fe384d317e8b1875f094";
    };
    x86_64-darwin = {
      target = "darwin_amd64";
      sha256 = "b263e2680b2852eb11e9af311e907d4b18a96f7f398bef48f327e5fdaa1d83a3";
    };
    aarch64-darwin = {
      target = "darwin_arm64";
      sha256 = "ba03d17db4fa10e5a67ce98fbb787b6beee8d97ade2ada0ef9a542fa1734bad5";
    };
  };
  kopiurPlatform = kopiurPlatforms.${pkgs.stdenv.hostPlatform.system};

  kopiur = pkgs.stdenv.mkDerivation {
    pname = "kopiur";
    version = kopiurVersion;

    src = pkgs.fetchurl {
      url = "https://github.com/home-operations/kopiur/releases/download/${kopiurVersion}/kubectl-kopiur_${kopiurVersion}_${kopiurPlatform.target}.tar.gz";
      sha256 = kopiurPlatform.sha256;
    };

    sourceRoot = ".";
    dontBuild = true;

    installPhase = ''
      install -Dm755 kopiur $out/bin/kopiur
    '';

    meta = {
      description = "A Kopia-native Kubernetes backup operator, written in Rust";
      homepage = "https://kopiur.home-operations.com/";
    };
  };

  # topf is not yet packaged in nixpkgs (https://github.com/NixOS/nixpkgs/pull/559285 is open
  # but unmerged); fetch the prebuilt release binary in the meantime.
  # https://github.com/postfinance/topf
  topfVersion = "0.6.0";
  topfPlatforms = {
    x86_64-linux = {
      target = "linux_amd64";
      sha256 = "458df4b25f4181a31ed361c0592194f7eb9e6e7b13e7096f8745453afdeaadfb";
    };
    aarch64-linux = {
      target = "linux_arm64";
      sha256 = "7e5d4bf21f07ba91b83c4653eb65dd3cf5ee67aa8fa4131ca403b38791476367";
    };
    x86_64-darwin = {
      target = "darwin_amd64";
      sha256 = "b4c76fb5985c2e0c73d6a365a5ae7a45f97f9d61cb502a01b1ee82e63da0b1cd";
    };
    aarch64-darwin = {
      target = "darwin_arm64";
      sha256 = "48b22175d61eadba0c287411c34a90f73dbaa716fd792b7b28625d3edbf870e2";
    };
  };
  topfPlatform = topfPlatforms.${pkgs.stdenv.hostPlatform.system};

  topf = pkgs.stdenv.mkDerivation {
    pname = "topf";
    version = topfVersion;

    src = pkgs.fetchurl {
      url = "https://github.com/postfinance/topf/releases/download/v${topfVersion}/topf_${topfPlatform.target}.tar.gz";
      sha256 = topfPlatform.sha256;
    };

    sourceRoot = ".";
    dontBuild = true;

    installPhase = ''
      install -Dm755 topf $out/bin/topf
    '';

    meta = {
      description = "Talos orchestrator by PostFinance";
      homepage = "https://github.com/postfinance/topf";
    };
  };

  # kubectl-ate is the Agent Substrate kubectl plugin, published as a release binary.
  # Keep it on the same release as the Substrate Helm charts in argocd/apps/kagent.
  kubectlAteVersion = "1.1.0";
  kubectlAtePlatforms = {
    x86_64-linux = {
      target = "linux-amd64";
      sha256 = "249ad8d16424c61bc03a941f47212de70288a212407b95084d058532bced320e";
    };
    aarch64-linux = {
      target = "linux-arm64";
      sha256 = "82f06112165fc7256b7721fbced6b10bce70caa815ff6e85c4d34e52cc0aeca0";
    };
    x86_64-darwin = {
      target = "darwin-amd64";
      sha256 = "1491a704dbf2d28afc61edcd82b2c2debed9116d32dd54eadbb5982e134de58a";
    };
    aarch64-darwin = {
      target = "darwin-arm64";
      sha256 = "8cc3c176094a0f5654f961a357666286496032720862b690f69065e5f9a5f25d";
    };
  };
  kubectlAtePlatform = kubectlAtePlatforms.${pkgs.stdenv.hostPlatform.system};

  kubectl-ate = pkgs.stdenv.mkDerivation {
    pname = "kubectl-ate";
    version = kubectlAteVersion;

    src = pkgs.fetchurl {
      url = "https://github.com/agent-substrate/substrate/releases/download/v${kubectlAteVersion}/kubectl-ate-${kubectlAtePlatform.target}";
      sha256 = kubectlAtePlatform.sha256;
    };

    dontUnpack = true;
    dontBuild = true;

    installPhase = ''
      install -Dm755 $src $out/bin/kubectl-ate
    '';

    meta = {
      description = "kubectl plugin for managing Agent Substrate";
      homepage = "https://github.com/agent-substrate/substrate";
    };
  };

in
pkgs.mkShell {
  packages = [
    kopiur
    pkgs.cilium-cli
    pkgs.cloudflared
    pkgs.age
    pkgs.argocd
    pkgs.sops
    pkgs.helmfile
    pkgs.kustomize
    pkgs.kubectl
    pkgs.talosctl
    pkgs.kubernetes-helm
    topf
    pkgs.cmctl
    pkgs.kubectl-cnpg
    pkgs.kubectl-rook-ceph
    pkgs.kubectl-view-secret
    kubectl-ate
    pkgs.infisical
    pkgs.yq-go
    pkgs.prek
    pkgs.yamllint
    pkgs.cosign
    pkgs.kopia
  ];

  KUBECONFIG = "${toString ./.}/kubeconfig";
  SOPS_AGE_KEY_FILE = "${toString ./.}/age.key";
  TALOSCONFIG = "${toString ./.}/talos/talosconfig";

}
