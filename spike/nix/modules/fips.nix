# The OpenSSL setup vxsuite's libs/auth expects, with the FIPS provider:
#
#   /etc/ssl/openssl.cnf -> /vx/config/openssl.cnf ->
#     /etc/ssl/openssl.default.cnf (fips=yes)  OR  libs/auth/config/openssl.vx-tpm.cnf
#
# /vx/config/fipsmodule.cnf is written by `openssl fipsinstall` on first boot.
{ lib, pkgs, ... }:
let
  openssl = pkgs.vx.openssl;
in
{
  environment.systemPackages = [ (lib.hiPrio openssl.bin) ];

  environment.etc."ssl/openssl.default.cnf".source =
    ../../../playbooks/trusted_build/files/openssl-3.0.9.cnf;
  environment.etc."ssl/openssl.cnf".source = "/vx/config/openssl.cnf";

  systemd.tmpfiles.rules = [
    "d /var/lib/vx/config 0755 root root -"
    "L+ /vx/config - - - - /var/lib/vx/config"
    # Reset to the default (non-TPM) config on every boot.
    "L+ /var/lib/vx/config/openssl.cnf - - - - /etc/ssl/openssl.default.cnf"
  ];

  systemd.services.vx-fips-install = {
    description = "Install and self-test the OpenSSL FIPS provider";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-tmpfiles-setup.service" ];
    unitConfig.ConditionPathExists = "!/var/lib/vx/config/fipsmodule.cnf";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # The default config includes the file this writes, so don't load it here.
      Environment = "OPENSSL_CONF=/dev/null";
      ExecStart = "${openssl.bin}/bin/openssl fipsinstall -out /var/lib/vx/config/fipsmodule.cnf -module ${openssl.out}/lib/ossl-modules/fips.so";
    };
  };
}
