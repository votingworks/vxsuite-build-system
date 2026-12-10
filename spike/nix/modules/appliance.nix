# What every VxSuite machine shares: a UKI with a dm-verity protected,
# read-only /nix/store (erofs), tmpfs root, and a /var partition that
# systemd-repart creates and TPM-encrypts on first boot.
{
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}:
let
  cfg = config.vx;
  inherit (config.image.repart.verityStore) partitionIds;
  efiArch = lib.toUpper pkgs.stdenv.hostPlatform.efiArch;
in
{
  imports = [
    "${modulesPath}/image/repart.nix"
    "${modulesPath}/profiles/image-based-appliance.nix"
    "${modulesPath}/profiles/perlless.nix"
    ./fips.nix
    ./kiosk.nix
  ];

  options.vx = {
    machineType = lib.mkOption {
      type = lib.types.enum [
        "admin"
        "central-scan"
        "mark"
        "mark-scan"
        "print"
        "scan"
      ];
    };
    qa = lib.mkEnableOption "QA access (root password, console and SSH login, DHCP)";
    modelName = lib.mkOption { type = lib.types.str; };
    codeVersion = lib.mkOption { type = lib.types.str; };
    codeTag = lib.mkOption {
      type = lib.types.str;
      default = "";
    };
    appEnvironment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      readOnly = true;
      default = {
        VX_CONFIG_ROOT = "/vx/config";
        VX_METADATA_ROOT = "/vx/code";
      };
    };
    withMachineConfig = lib.mkOption {
      type = lib.types.functionTo lib.types.str;
      readOnly = true;
      description = "Wraps a command so it runs with the VX_MACHINE_* environment, like run-<app>.sh.";
      default =
        cmd:
        toString (
          pkgs.writeShellScript "with-vx-machine-config" ''
            source ${pkgs.vx.completeSystem}/config/read-vx-machine-config.sh
            exec ${cmd}
          ''
        );
    };
  };

  config = {
    system.stateVersion = "26.11";
    system.image.id = "vx${cfg.machineType}";
    system.image.version = "0.0.1";
    networking.hostName = "VotingWorks";
    users.users.root.password = lib.mkIf cfg.qa "insecure";
    # Production images have no interactive logins at all.
    users.allowNoPasswordLogin = !cfg.qa;
    environment.systemPackages = lib.optionals cfg.qa [ pkgs.curl ];
    networking.useDHCP = cfg.qa;
    services.openssh = lib.mkIf cfg.qa {
      enable = true;
      settings.PermitRootLogin = "yes";
    };

    boot.loader.grub.enable = false;
    # The last console= gets /dev/console, so QA boot messages show on screen as well as serial.
    boot.kernelParams = [ "panic=3" ] ++ lib.optionals cfg.qa [ "console=ttyS0,115200" "console=tty0" ];
    boot.initrd.availableKernelModules = [
      "virtio_pci"
      "virtio_blk"
      "virtio_scsi"
      "sd_mod"
      "ahci"
      "nvme"
      "xhci_pci"
      "usb_storage"
      "uas"
      "sdhci_pci"
      "mmc_block"
    ];
    hardware.enableRedistributableFirmware = true;
    hardware.cpu.intel.updateMicrocode = true;
    hardware.cpu.amd.updateMicrocode = true;

    fileSystems."/" = {
      fsType = "tmpfs";
      options = [ "mode=0755" ];
    };

    # Persistent, encrypted state, created on first boot.
    boot.initrd.systemd.repart = {
      enable = true;
      device = "/dev/vx-boot-disk";
    };
    # udev marks the disk holding the ESP the firmware booted the UKI from.
    boot.initrd.services.udev.rules = ''
      SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", ENV{ID_PART_GPT_AUTO_ROOT_DISK}=="1", SYMLINK+="vx-boot-disk"
    '';
    boot.initrd.systemd.services.systemd-repart = {
      requires = [ "dev-vx\\x2dboot\\x2ddisk.device" ];
      after = [ "dev-vx\\x2dboot\\x2ddisk.device" ];
    };
    systemd.repart.partitions."30-var" = {
      Type = "var";
      Label = "var";
      Format = "ext4";
      Encrypt = "tpm2";
      SizeMinBytes = "512M";
    }
    # QA machines get Secure Boot turned on and off; a PCR 7 binding would lock /var after that.
    // lib.optionalAttrs cfg.qa { TPM2PCRs = ""; };
    boot.initrd.luks.devices.var = {
      device = "/dev/disk/by-partlabel/var";
      crypttabExtraOpts = [ "tpm2-device=auto" ];
    };
    fileSystems."/var" = {
      device = "/dev/mapper/var";
      fsType = "ext4";
      neededForBoot = true;
    };

    image.repart = {
      enable = true;
      name = "vx${cfg.machineType}";
      verityStore = {
        enable = true;
        ukiPath = "/EFI/BOOT/BOOT${efiArch}.EFI";
      };
      partitions.${partitionIds.esp}.repartConfig = {
        Type = "esp";
        Format = "vfat";
        SizeMinBytes = "96M";
      };
      partitions.${partitionIds.store}.repartConfig.Compression = "lz4hc";
    };

    system.activationScripts.usrbinenv = lib.mkForce "";
    # CUPS filters pull perl into the closure.
    system.forbiddenDependenciesRegexes = lib.mkForce [ ];

    users.users.vx-services = {
      isSystemUser = true;
      group = "vx-services";
      home = "/var/lib/vx/services";
      createHome = true;
    };
    users.groups.vx-services = { };

    # Build-time facts are read-only; machine-id is set per machine at provisioning.
    systemd.tmpfiles.rules =
      let
        file = name: text: "${pkgs.writeText name "${text}\n"}";
      in
      [
        "L+ /vx/code/app-scripts - - - - ${pkgs.vx.app-scripts}"
        "L+ /vx/code/code-version - - - - ${file "code-version" cfg.codeVersion}"
        "L+ /vx/code/code-tag - - - - ${file "code-tag" cfg.codeTag}"
        "L+ /var/lib/vx/config/machine-type - - - - ${file "machine-type" cfg.machineType}"
        "L+ /var/lib/vx/config/machine-manufacturer - - - - ${file "machine-manufacturer" "VotingWorks"}"
        "L+ /var/lib/vx/config/machine-model-name - - - - ${file "machine-model-name" cfg.modelName}"
        "L+ /var/lib/vx/config/is-qa-image - - - - ${file "is-qa-image" (if cfg.qa then "1" else "0")}"
        "f /var/lib/vx/config/machine-id 0644 root root - 0000"
      ];
    security.sudo.extraConfig = ''
      Defaults!/vx/code/app-scripts/pactl.sh !log_allowed, !pam_session
      vx-services ALL=(root:ALL) NOPASSWD: /vx/code/vxsuite/libs/auth/src/intermediate-scripts/*
      vx-services ALL=(root:ALL) NOPASSWD: /vx/code/vxsuite/libs/backend/intermediate-scripts/*
      vx-services ALL=(root:ALL) NOPASSWD: /vx/code/vxsuite/libs/usb-drive/scripts/*
      vx-services ALL=(root:ALL) NOPASSWD: /vx/code/app-scripts/pactl.sh
      vx-services ALL=(root:ALL) NOPASSWD: /vx/code/app-scripts/paplay.sh
    '';

    services.pcscd.enable = true;
    # pcscd only lets polkit-authorized non-root clients in.
    security.polkit.extraConfig = ''
      polkit.addRule(function (action, subject) {
        if (action.id.indexOf("org.debian.pcsc-lite.") == 0 && subject.user == "vx-services") {
          return polkit.Result.YES;
        }
      });
    '';
    services.printing.enable = true;
    # Like the Debian build's initial rules: allow everything (scanner, card reader, USB drives).
    services.usbguard = {
      enable = true;
      rules = "allow";
      implicitPolicyTarget = "allow";
    };
    networking.firewall.enable = true;
  };
}
