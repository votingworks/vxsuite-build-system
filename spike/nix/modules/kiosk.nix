# X + openbox + kiosk-browser on tty1 as vx-ui, like vxsuite-complete-system's
# getty autologin -> vx-ui-shell -> startx -> xinitrc.
{ lib, pkgs, ... }:
let
  kiosk-browser = pkgs.vx.kiosk-browser;
  xinitrc = pkgs.writeShellScript "xinitrc" ''
    trap "" SIGINT SIGTSTP SIGQUIT
    ${pkgs.xset}/bin/xset -dpms
    ${pkgs.xset}/bin/xset s off
    ${pkgs.xset}/bin/xset s noblank
    ${pkgs.unclutter-xfixes}/bin/unclutter --timeout 0 --hide-on-touch &
    (
      until ${pkgs.curl}/bin/curl -fs -o /dev/null http://localhost:3000/; do sleep 1; done
      while true; do
        echo "starting kiosk-browser"
        ${lib.getExe kiosk-browser} --url http://localhost:3000/ || true
      done 2>&1 | ${pkgs.util-linux}/bin/logger --tag votingworksapp
    ) &
    exec ${pkgs.openbox}/bin/openbox-session
  '';
in
{
  users.users.vx-ui = {
    isNormalUser = true;
    home = "/var/lib/vx/ui";
    createHome = true;
    extraGroups = [
      "video"
      "audio"
      "input"
    ];
  };

  services.xserver = {
    enable = true;
    displayManager.startx.enable = true;
    excludePackages = [ pkgs.xterm ];
  };
  services.xserver.desktopManager.xterm.enable = false;
  fonts.enableDefaultPackages = false;
  fonts.packages = [ pkgs.dejavu_fonts ];
  # On by default with X; pulls in espeak/mbrola/flite (~800 MiB). VxMark would want a voice.
  services.speechd.enable = false;

  systemd.defaultUnit = "graphical.target";
  systemd.services.vx-kiosk = {
    description = "VxSuite kiosk (X, openbox, kiosk-browser) on tty1";
    after = [
      "systemd-user-sessions.service"
      "systemd-logind.service"
    ];
    conflicts = [ "getty@tty1.service" ];
    wantedBy = [ "graphical.target" ];
    serviceConfig = {
      User = "vx-ui";
      PAMName = "login";
      TTYPath = "/dev/tty1";
      TTYReset = true;
      TTYVHangup = true;
      TTYVTDisallocate = true;
      StandardInput = "tty-fail";
      StandardOutput = "journal";
      StandardError = "journal";
      UtmpIdentifier = "tty1";
      UtmpMode = "user";
      WorkingDirectory = "/var/lib/vx/ui";
      ExecStart = "${pkgs.xinit}/bin/startx ${xinitrc} -- :0 vt1 -keeptty -nolisten tcp";
      Restart = "always";
    };
  };
}
