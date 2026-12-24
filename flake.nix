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

      # TEMP: drop once FreshRSS stops building the SimplePie Locator when
      # autodiscovery is off (upstream report TBD; see rueb/systems#160).
      # FreshRSS/simplepie#98, shipped in FreshRSS 1.31.0, swapped Locator's HTML
      # parse from DOMDocument::loadHTML to \Dom\HTMLDocument::createFromString --
      # which, unlike the legacy call, is counted against PHP's memory_limit.
      # SimplePie::init() builds a Locator on every fetch unless force_feed is
      # set, and Locator::__construct parses the whole response body for a
      # discovery check that FreshRSS (LOCATOR_NONE) never runs. A 16 MB feed then
      # fatals actualize_script.php at PHP's 128M CLI default and takes every
      # other feed down with it. Skipping the Locator under LOCATOR_NONE is what
      # force_feed already does; this keeps the cache keys force_feed would move.
      freshrss-lazy-locator = final: prev: {
        freshrss = prev.freshrss.overrideAttrs (
          finalAttrs: prevAttrs: {
            postPatch = prevAttrs.postPatch + ''
              substituteInPlace lib/simplepie/simplepie/src/SimplePie.php \
                --replace 'if (!$this->force_feed) {' 'if (!$this->force_feed && $this->autodiscovery !== self::LOCATOR_NONE) {'
            '';
          }
        );
      };

      # TEMP: drop once nixos-26.05 carries cloud-hypervisor > 53.1.
      # 53.1 is marked insecure (GHSA-v7p5-939x-236r), which fails the homeserver
      # eval through libvirtd's virtchd unit. Attrs copied from nixpkgs master.
      cloud-hypervisor-fix = final: prev: {
        cloud-hypervisor = prev.cloud-hypervisor.overrideAttrs (finalAttrs: prevAttrs: {
          version = "55.0";
          src = prevAttrs.src.override {
            rev = "v55.0";
            hash = "sha256-KqZkfyRfyujFsCOo8SGRsrHFfZR14DHi8b6Y6ZbMdck=";
          };
          cargoHash = "sha256-oLn2l4v0tXwnYn0OjjWNTrGO4HSsiMfMrQ+mDbMGB4I=";
          # buildRustPackage bakes cargoDeps from the call-time cargoHash, so the
          # vendor staging drv must be re-hashed by hand (cf. deno-revert history).
          cargoDeps = prevAttrs.cargoDeps.overrideAttrs (_: prevDeps: {
            vendorStaging = prevDeps.vendorStaging.overrideAttrs (_: {
              outputHash = "sha256-oLn2l4v0tXwnYn0OjjWNTrGO4HSsiMfMrQ+mDbMGB4I=";
            });
          });
          # 55.0 fixes GHSA-v7p5-939x-236r upstream; drop the flag inherited from 53.1.
          meta = prevAttrs.meta // { knownVulnerabilities = [ ]; };
        });
      };

      # Drop-in place for nixpkgs backports.
      overlays = [ freshrss-lazy-locator cloud-hypervisor-fix ];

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
          # freshrss (and anything else pinned to unstable) is patched from here.
          inherit system overlays;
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

        "x220" = nixpkgs.lib.nixosSystem {
          modules = [
            ./nix/machines/x220/configuration.nix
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

          # `nix run .#weather` -- see nix/pkgs/weather/package.nix.
          weather = nixpkgsFor."x86_64-linux".callPackage ./nix/pkgs/weather/package.nix { };
        };

      # `nix fmt` target: the formatter RFC 166 names as canonical. It has to be
      # named `nixfmt`; `pkgs.formatter` is an unrelated GUI app.
      formatter = forAllSystems (system: nixpkgsFor.${system}.nixfmt);
    };
}
