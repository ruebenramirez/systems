{
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.05";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };

    llama-cpp = {
      url = "github:ggml-org/llama.cpp/v0.4.1";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };

    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    systems-secrets.url = "git+https://code.rueb.dev/rueb/systems-secrets.git";

  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-unstable,
      disko,
      nixos-hardware,
      llama-cpp,
      sops-nix,
      systems-secrets,
      ...
    }@inputs:

    let
      # List of supported systems
      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
        "armv7l-linux"
        "armv6l-linux"
      ];

      # Helper function to create attribute sets for each system
      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;

      # TEMP: drop once nixos-26.05 carries NixOS/nixpkgs@a2f6dfcf86 (revert of
      # deno 2.9.8 / rusty-v8 150.4.0; rusty-v8 150.4.0 fails `gn gen`, exit 101).
      # buildRustPackage freezes cargoDeps (fixed-output vendor drv) at call time;
      # overriding cargoHash alone leaves the stale outputHash. Patch vendorStaging too.
      deno-revert = final: prev: {
        deno = (prev.deno.override {
          librusty_v8 = prev.deno.passthru.librusty_v8.overrideAttrs (finalAttrs: prevAttrs: {
            version = "149.3.0";
            src = prevAttrs.src.override {
              tag = "v149.3.0";
              hash = "sha256-hQfSDpdQBeQrOerXi+fI6mGCXkFH2ro90eWZX7xcwjA=";
            };
            patches = builtins.filter (p: baseNameOf p != "c_additional_outputs.patch") prevAttrs.patches;
            cargoHash = "sha256-ROz8f+o/OVNKSm4Hp1z4eCI2pmlNTUpBZ5447uvVXUk=";
            cargoDeps = prevAttrs.cargoDeps.overrideAttrs (_: prevDeps: {
              vendorStaging = prevDeps.vendorStaging.overrideAttrs (_: {
                outputHash = "sha256-ROz8f+o/OVNKSm4Hp1z4eCI2pmlNTUpBZ5447uvVXUk=";
              });
            });
          });
        }).overrideAttrs (finalAttrs: prevAttrs: {
          version = "2.8.3";
          src = prevAttrs.src.override {
            tag = "v2.8.3";
            hash = "sha256-jOcIrZj+830XMZJcgTm0C4yDvk96dbW7RYGgyhLHS4Y=";
          };
          cargoHash = "sha256-QtCkmNXOrtl4T4NSESV7J3qiyKMwMOoa4oWfTZIJRMc=";
          # buildRustPackage bakes buildFeatures into cargoBuildFeatures/
          # cargoCheckFeatures at call time; overriding buildFeatures leaves the
          # 2.9.8 "v8" feature in the cargo flags, which 2.8.3 lacks.
          cargoBuildFeatures = [ "__vendored_zlib_ng" ];
          cargoCheckFeatures = [ "__vendored_zlib_ng" ];
          checkFlags = builtins.filter (f: f != "--skip=util::temp::test::test_ensure_secure_temp_parent_rejects_non_sticky_writable_dir") prevAttrs.checkFlags;
          cargoDeps = prevAttrs.cargoDeps.overrideAttrs (_: prevDeps: {
            vendorStaging = prevDeps.vendorStaging.overrideAttrs (_: {
              outputHash = "sha256-QtCkmNXOrtl4T4NSESV7J3qiyKMwMOoa4oWfTZIJRMc=";
            });
          });
        });
      };

      # Drop-in place for nixpkgs backports; keep empty (stock nixpkgs goal).
      overlays = [ deno-revert ];

      # TEMP: drop once nixos-unstable carries NixOS/nixpkgs@92b03f1f2b.
      # go 1.27.4 rejects -l:libcronet.a in #cgo LDFLAGS; upstream allows it explicitly.
      sing-box-fix = final: prev: {
        sing-box = prev.sing-box.overrideAttrs (finalAttrs: prevAttrs: {
          env = prevAttrs.env // {
            CGO_LDFLAGS_ALLOW = "-l:libcronet\\.a";
          };
        });
      };

      # Create nixpkgs for each system
      nixpkgsFor = forAllSystems (
        system:
        import nixpkgs {
          inherit system overlays;
          config = {
            allowUnfree = true;
            permittedInsecurePackages = [ "immich-2.7.5" ];
          };
        }
      );

      # Create unstable for each system
      unstableFor = forAllSystems (
        system:
        import nixpkgs-unstable {
          inherit system;
          overlays = [ sing-box-fix ];
          config.allowUnfree = true;
        }
      );

    in
    {

      # active machines
      nixosConfigurations = {

        "dev-vm-xps" = nixpkgs.lib.nixosSystem {
          modules = [
            ./nix/machines/dev-vm-xps/configuration.nix
            disko.nixosModules.disko
            sops-nix.nixosModules.sops
            nixpkgs.nixosModules.readOnlyPkgs
            {
              nixpkgs.pkgs = nixpkgsFor."x86_64-linux";
              _module.args = {
                pkgs-unstable = unstableFor."x86_64-linux";
                inherit systems-secrets;
                secretFile = service: { sopsFile = systems-secrets + "/secrets/" + service + ".yaml"; };
              };
            }
          ];
        };

        "download-vm-xps" = nixpkgs.lib.nixosSystem {
          modules = [
            ./nix/machines/download-vm-xps/configuration.nix
            disko.nixosModules.disko
            sops-nix.nixosModules.sops
            nixpkgs.nixosModules.readOnlyPkgs
            {
              nixpkgs.pkgs = nixpkgsFor."x86_64-linux";
              _module.args = {
                pkgs-unstable = unstableFor."x86_64-linux";
                inherit systems-secrets;
                secretFile = service: { sopsFile = systems-secrets + "/secrets/" + service + ".yaml"; };
              };
            }
          ];
        };

        "forgejo-ci-runner-vm" = nixpkgs.lib.nixosSystem {
          modules = [
            ./nix/machines/forgejo-ci-runner-vm/configuration.nix
            disko.nixosModules.disko
            sops-nix.nixosModules.sops
            nixpkgs.nixosModules.readOnlyPkgs
            {
              nixpkgs.pkgs = nixpkgsFor."x86_64-linux";
              _module.args = {
                pkgs-unstable = unstableFor."x86_64-linux";
                inherit systems-secrets;
                secretFile = service: { sopsFile = systems-secrets + "/secrets/" + service + ".yaml"; };
              };
            }
          ];
        };

        "driver" = nixpkgs.lib.nixosSystem {
          modules = [
            ./nix/machines/driver/configuration.nix
            sops-nix.nixosModules.sops
            nixpkgs.nixosModules.readOnlyPkgs
            {
              nixpkgs.pkgs = nixpkgsFor."x86_64-linux";
              _module.args = {
                pkgs-unstable = unstableFor."x86_64-linux";
                inherit systems-secrets;
                secretFile = service: { sopsFile = systems-secrets + "/secrets/" + service + ".yaml"; };
              };
            }
          ];
        };

        "homeserver" = nixpkgs.lib.nixosSystem {
          modules = [
            ./nix/machines/homeserver/configuration.nix
            sops-nix.nixosModules.sops
            nixpkgs.nixosModules.readOnlyPkgs
            {
              nixpkgs.pkgs = nixpkgsFor."x86_64-linux";
              _module.args = {
                pkgs-unstable = unstableFor."x86_64-linux";
                inherit systems-secrets;
                secretFile = service: { sopsFile = systems-secrets + "/secrets/" + service + ".yaml"; };
              };
            }
          ];
        };

        "fwai0" = nixpkgs.lib.nixosSystem {
          modules = [
            ./nix/machines/fwai0/configuration.nix
            sops-nix.nixosModules.sops
            nixpkgs.nixosModules.readOnlyPkgs
            {
              nixpkgs.pkgs = nixpkgsFor."x86_64-linux";
              _module.args = {
                pkgs-unstable = unstableFor."x86_64-linux";
                llama-cpp-upstream-vulkan = llama-cpp.packages."x86_64-linux".vulkan.override {
                  useWebUi = false;
                };
                inherit systems-secrets;
                secretFile = service: { sopsFile = systems-secrets + "/secrets/" + service + ".yaml"; };
              };
            }
          ];
        };

        "pi-syncoid-target" = nixpkgs.lib.nixosSystem {
          modules = [
            nixos-hardware.nixosModules.raspberry-pi-4
            sops-nix.nixosModules.sops
            "${nixpkgs}/nixos/modules/installer/sd-card/sd-image-aarch64.nix"
            ./nix/machines/pi-syncoid-target/configuration.nix
            nixpkgs.nixosModules.readOnlyPkgs
            {
              nixpkgs.pkgs = nixpkgsFor."aarch64-linux";
              _module.args = {
                pkgs-unstable = unstableFor."aarch64-linux";
                inherit systems-secrets;
                secretFile = service: { sopsFile = systems-secrets + "/secrets/" + service + ".yaml"; };
              };
            }
          ];
        };

        "ssdnodes-1" = nixpkgs.lib.nixosSystem {
          modules = [
            ./nix/machines/ssdnodes-1/configuration.nix
            disko.nixosModules.disko
            sops-nix.nixosModules.sops
            nixpkgs.nixosModules.readOnlyPkgs
            {
              nixpkgs.pkgs = nixpkgsFor."x86_64-linux";
              _module.args = {
                pkgs-unstable = unstableFor."x86_64-linux";
                inherit systems-secrets;
                secretFile = service: { sopsFile = systems-secrets + "/secrets/" + service + ".yaml"; };
              };
            }
          ];
        };

        "xps17" = nixpkgs.lib.nixosSystem {
          modules = [
            ./nix/machines/xps17/configuration.nix
            sops-nix.nixosModules.sops
            nixpkgs.nixosModules.readOnlyPkgs
            {
              nixpkgs.pkgs = nixpkgsFor."x86_64-linux";
              _module.args = {
                pkgs-unstable = unstableFor."x86_64-linux";
                inherit systems-secrets;
                secretFile = service: { sopsFile = systems-secrets + "/secrets/" + service + ".yaml"; };
              };
            }
          ];
        };

        "k3s-1" = nixpkgs.lib.nixosSystem {
          modules = [
            ./nix/machines/k3s-1/configuration.nix
            disko.nixosModules.disko
            sops-nix.nixosModules.sops
            nixpkgs.nixosModules.readOnlyPkgs
            {
              nixpkgs.pkgs = nixpkgsFor."x86_64-linux";
              _module.args = {
                pkgs-unstable = unstableFor."x86_64-linux";
                inherit systems-secrets;
                secretFile = service: { sopsFile = systems-secrets + "/secrets/" + service + ".yaml"; };
              };
            }
          ];
        };

        "k3s-2" = nixpkgs.lib.nixosSystem {
          modules = [
            ./nix/machines/k3s-2/configuration.nix
            disko.nixosModules.disko
            sops-nix.nixosModules.sops
            nixpkgs.nixosModules.readOnlyPkgs
            {
              nixpkgs.pkgs = nixpkgsFor."x86_64-linux";
              _module.args = {
                pkgs-unstable = unstableFor."x86_64-linux";
                inherit systems-secrets;
                secretFile = service: { sopsFile = systems-secrets + "/secrets/" + service + ".yaml"; };
              };
            }
          ];
        };

        "k3s-3" = nixpkgs.lib.nixosSystem {
          modules = [
            ./nix/machines/k3s-3/configuration.nix
            disko.nixosModules.disko
            sops-nix.nixosModules.sops
            nixpkgs.nixosModules.readOnlyPkgs
            {
              nixpkgs.pkgs = nixpkgsFor."x86_64-linux";
              _module.args = {
                pkgs-unstable = unstableFor."x86_64-linux";
                inherit systems-secrets;
                secretFile = service: { sopsFile = systems-secrets + "/secrets/" + service + ".yaml"; };
              };
            }
          ];
        };

        "hermes-vm-xps" = nixpkgs.lib.nixosSystem {
          modules = [
            ./nix/machines/hermes-vm-xps/configuration.nix
            disko.nixosModules.disko
            sops-nix.nixosModules.sops
            nixpkgs.nixosModules.readOnlyPkgs
            {
              nixpkgs.pkgs = nixpkgsFor."x86_64-linux";
              _module.args = {
                pkgs-unstable = unstableFor."x86_64-linux";
                inherit systems-secrets;
                secretFile = service: { sopsFile = systems-secrets + "/secrets/" + service + ".yaml"; };
              };
            }
          ];
        };

      };

      # Unified Incus VM images: `nix build .#<vm>-incus-image` then import
      # with incus / the OpenTofu `incus_image` resource.
      packages."x86_64-linux" =
        let
          mkIncusImage = import ./nix/lib/mk-incus-image.nix {
            pkgs = nixpkgsFor."x86_64-linux";
          };
        in
        {
          "dev-vm-xps-incus-image" = mkIncusImage self.nixosConfigurations."dev-vm-xps";
          "download-vm-xps-incus-image" = mkIncusImage self.nixosConfigurations."download-vm-xps";
          "forgejo-ci-runner-vm-incus-image" = mkIncusImage self.nixosConfigurations."forgejo-ci-runner-vm";
          "hermes-vm-xps-incus-image" = mkIncusImage self.nixosConfigurations."hermes-vm-xps";
          "k3s-1-incus-image" = mkIncusImage self.nixosConfigurations."k3s-1";
          "k3s-2-incus-image" = mkIncusImage self.nixosConfigurations."k3s-2";
          "k3s-3-incus-image" = mkIncusImage self.nixosConfigurations."k3s-3";
        };

      # `nix fmt` target: the formatter RFC 166 names as canonical. It has to be
      # named `nixfmt`; `pkgs.formatter` is an unrelated GUI app.
      formatter = forAllSystems (system: nixpkgsFor.${system}.nixfmt);
    };
}
