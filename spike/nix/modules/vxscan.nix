{
  config,
  lib,
  pkgs,
  ...
}:
let
  app = pkgs.vx.vxscan;
  playwrightEnv = {
    PLAYWRIGHT_BROWSERS_PATH = "${app.playwrightBrowsers}";
    PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = "1";
  };
in
{
  vx.machineType = "scan";
  vx.modelName = "VxScan";

  # QA: render a PDF through Playwright the way libs/printing does.
  environment.systemPackages = lib.optional config.vx.qa (
    pkgs.writeShellScriptBin "vx-playwright-smoke" ''
      cd ${app}/vxsuite/libs/printing
      ${lib.toShellVars playwrightEnv}
      export PLAYWRIGHT_BROWSERS_PATH PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS
      exec ${pkgs.vx.nodejs}/bin/node --input-type=module -e "
        import { chromium } from 'playwright';
        const browser = await chromium.launch({ args: ['--font-render-hinting=none'] });
        const page = await browser.newPage();
        await page.setContent('<h1>VxScan</h1>');
        const pdf = await page.pdf();
        console.log('rendered PDF:', pdf.length, 'bytes, chromium', browser.version());
        await browser.close();
      "
    ''
  );

  systemd.tmpfiles.rules = [ "L+ /vx/code/vxsuite - - - - ${app}/vxsuite" ];

  # QEMU's HDA card and real hardware both show up as alsa_output.pci-*.
  services.pulseaudio.enable = true;
  services.pipewire.enable = false;

  systemd.services.vx-scan-frontend = {
    wantedBy = [ "multi-user.target" ];
    environment = config.vx.appEnvironment // {
      NODE_ENV = "production";
    };
    serviceConfig = {
      User = "vx-services";
      WorkingDirectory = "${app}/vxsuite/apps/scan/frontend/prodserver";
      ExecStart = config.vx.withMachineConfig "${pkgs.vx.nodejs}/bin/node index.js";
      Restart = "always";
    };
  };

  systemd.services.vx-scan-backend = {
    wantedBy = [ "multi-user.target" ];
    environment =
      config.vx.appEnvironment
      // {
        NODE_ENV = "production";
        SCAN_WORKSPACE = "/var/lib/vx/data/module-scan";
      }
      // playwrightEnv;
    path = [
      pkgs.vx.openssl.bin
      "/run/wrappers"
    ];
    serviceConfig = {
      User = "vx-services";
      WorkingDirectory = "${app}/vxsuite/apps/scan/backend";
      ExecStart = config.vx.withMachineConfig "${pkgs.vx.nodejs}/bin/node --import @votingworks/tsx-hook ./src/index.ts";
      Restart = "always";
      StateDirectory = "vx/data/module-scan";
    };
  };
}
