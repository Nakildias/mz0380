{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.hardware.mz0380;
  minimumKernel = "6.12";
  kernelVersion = lib.versions.majorMinor config.boot.kernelPackages.kernel.version;

  udevRules = pkgs.runCommand "mz0380-udev-rules" { } ''
    install -Dm644 ${../config/90-mz0380.rules} "$out/lib/udev/rules.d/90-mz0380.rules"
  '';
in
{
  options.hardware.mz0380 = {
    enable = lib.mkEnableOption ''
      the mz0380 kernel module for the Elgato 4K60 Pro MK.1 (PCI 12ab:0371).

      The card needs an IOMMU with DMA translation (AMD-Vi or Intel VT-d):
      without it the driver refuses to load, because the card's firmware
      writes once to bus address 0x60000000. Do not set `iommu=pt`,
      `amd_iommu=off` or `intel_iommu=off`; on Intel add
      `boot.kernelParams = [ "intel_iommu=on" ];` if needed. Check with
      `cat /sys/kernel/iommu_groups/*/type` (DMA or DMA-FQ).

      The module loads automatically through its PCI alias when the card is
      present, so it is not added to boot.kernelModules'';

    package = lib.mkOption {
      type = lib.types.package;
      default = config.boot.kernelPackages.callPackage ./packages/driver.nix { };
      defaultText = lib.literalExpression "config.boot.kernelPackages.callPackage ./packages/driver.nix { }";
      description = "The mz0380 driver package, built against the configured kernel.";
    };

    audioProfile.enable = lib.mkEnableOption "the PipeWire/PulseAudio profile set and udev rule for the card's HDMI audio" // {
      default = true;
    };

    cli = {
      enable = lib.mkEnableOption "the mz0380-cli helper (with a capture-card-cli alias)" // {
        default = true;
      };

      package = lib.mkOption {
        type = lib.types.package;
        default = pkgs.callPackage ./packages/cli.nix { };
        defaultText = lib.literalExpression "pkgs.callPackage ./packages/cli.nix { }";
        description = "The mz0380-cli package.";
      };
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = lib.versionAtLeast kernelVersion minimumKernel;
            message = "mz0380 requires kernel >= ${minimumKernel}, found ${kernelVersion}.";
          }
        ];

        boot.extraModulePackages = [ cfg.package ];
        environment.systemPackages = lib.optional cfg.cli.enable cfg.cli.package;
      }

      (lib.mkIf cfg.audioProfile.enable {
        # The udev rule sets ACP_PROFILE_SET=mz0380-hdmi.conf for the card.
        services.udev.packages = [ udevRules ];

        # NixOS has no writable /usr/share/alsa-card-profile. PipeWire also looks
        # for profile sets under /etc/alsa-card-profile/mixer — this lookup is
        # untested with the MK.1; report on GitHub if the "HDMI input" profile
        # does not show up.
        environment.etc."alsa-card-profile/mixer/profile-sets/mz0380-hdmi.conf".source =
          ../config/mz0380-hdmi.conf;
      })
    ]
  );
}
