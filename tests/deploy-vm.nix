# A deploy to a real machine over OpenSSH, in VMs (needs KVM): `nix build .#deploy-test`. `ops`
# runs the very steps of a sealed machine's deploy program (lib/fleet/host.nix) against `server`:
#
#   good   a change arrives, stays, and leaves no rollback behind
#   cut    a system that closes the machine's firewall: nobody can reach it to repair it, and it
#          goes back to the good one by itself
#   broken a system whose activation fails is undone at once
#   status `fleet status` (lib/fleet/status.nix) tells what it runs, and what is wrong with it
#   again  the deploy after those works: nothing they left is in its way
{ pkgs, steps }:
let
  ssh = pkgs.runCommand "keys" { nativeBuildInputs = [ pkgs.openssh ]; } ''
    mkdir $out
    ssh-keygen -q -t ed25519 -N "" -C ops -f $out/ops
    ssh-keygen -q -t ed25519 -N "" -C server -f $out/server
  '';
  inherit (pkgs) lib;
  # fleet status, for a fleet of `server` and a machine that is not there; what the repo builds
  # for them (nix eval) is what the test puts in /tmp/want.json.
  status = pkgs.callPackage ../lib/fleet/status.nix {
    system = "x86_64-linux";
    hostKeys = "";
    addresses = "[server]=ssh:server";
    fleet-direct = lib.findFirst (s: s.name == "fleet-direct") null steps;
    nix = pkgs.writeShellScriptBin "nix" "cat /tmp/want.json";
    selectHosts = import ../lib/fleet/select.nix {
      inherit lib;
      table =
        map
          (name: {
            inherit name;
            user = "admin";
            state = "sealed";
            tags = [ "vm" ];
          })
          [
            "absent"
            "server"
          ];
    };
  };
  # The server's systems: variants of one configuration, so that the test can build them all.
  base = {
    networking.firewall.enable = true;
    services.openssh = {
      enable = true;
      hostKeys = [
        {
          path = "/etc/ssh/ssh_host_ed25519_key";
          type = "ed25519";
        }
      ];
      settings.PasswordAuthentication = false;
    };
    system.activationScripts.hostKey = lib.stringAfter [ "etc" ] ''
      install -D -m 600 ${ssh}/server /etc/ssh/ssh_host_ed25519_key
    '';
    users.users.admin = {
      isNormalUser = true;
      extraGroups = [ "wheel" ];
      openssh.authorizedKeys.keyFiles = [ "${ssh}/ops.pub" ];
    };
    security.sudo.wheelNeedsPassword = false;
    nix.settings.trusted-users = [ "admin" ];
    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
    nix.settings.substituters = lib.mkForce [ ];
    virtualisation.writableStore = true;
    specialisation = {
      good.configuration.environment.etc."deployed".text = "good";
      cut.configuration = {
        environment.etc."deployed".text = "cut";
        services.openssh.openFirewall = false;
        system.activationScripts.ran = "touch /root/cut-ran";
      };
      broken.configuration.system.activationScripts.broken = "touch /root/broken-ran; exit 1";
    };
  };
in
pkgs.testers.runNixOSTest {
  name = "fleet-deploy";
  nodes.server = base;
  nodes.ops = {
    environment.systemPackages = steps ++ [
      pkgs.nix
      status
    ];
    nix.settings.experimental-features = [ "nix-command" ];
    nix.settings.substituters = lib.mkForce [ ];
  };
  testScript =
    { nodes, ... }:
    let
      server = nodes.server.system.build.toplevel;
    in
    ''
      start_all()
      server.wait_for_unit("sshd.service")
      ops.wait_for_unit("multi-user.target")
      ops.succeed("install -D -m 600 ${ssh}/ops /root/.ssh/id_ed25519")

      key = server.succeed("cut -d' ' -f1-2 ${ssh}/server.pub").strip()
      ops.succeed(f"mkdir -p /run/s && fleet-direct /run/s server '{key}'")
      ops.succeed("fleet-wait /run/s admin up 60")

      def system(name):
          return server.succeed(f"readlink -f ${server}/specialisation/{name}").strip()

      def deploy(name, rollback):
          return f"fleet-activate /run/s admin {system(name)} switch admin {rollback} >&2"

      running = lambda: server.succeed("readlink -f /run/current-system").strip()
      default = lambda: server.succeed("readlink -f /nix/var/nix/profiles/system").strip()

      with subtest("only the recorded host key is accepted"):
          other = ops.succeed("cut -d' ' -f1-2 ${ssh}/ops.pub").strip()
          ops.succeed(f"mkdir -p /run/w && fleet-direct /run/w server '{other}'")
          ops.fail("/run/w/conn/bin/ssh -l admin fleet-target true")

      with subtest("nix copies through the session"):
          ops.succeed("echo hello >/tmp/hello && nix-store --add /tmp/hello >/tmp/path")
          ops.succeed("PATH=/run/s/conn/bin:$PATH nix copy --no-check-sigs --to ssh-ng://admin@fleet-target $(cat /tmp/path)")
          server.succeed("cat " + ops.succeed("cat /tmp/path").strip())

      with subtest("a good deploy stays"):
          ops.succeed(deploy("good", 60))
          assert running() == default() == system("good")
          server.fail("systemctl is-active fleet-rollback.timer")
          server.sleep(65)
          assert running() == system("good"), "it went back although it was reached"

      with subtest("a deploy that cuts the machine off is undone by the machine"):
          ops.fail(deploy("cut", 45))
          server.succeed("test -e /root/cut-ran") # it did run, so it was undone, not refused
          assert running() == default() == system("good")
          ops.succeed("/run/s/conn/bin/ssh -l admin fleet-target grep -x good /etc/deployed")

      with subtest("an activation that fails is undone at once"):
          ops.fail(deploy("broken", 600))
          server.succeed("test -e /root/broken-ran")
          server.wait_until_succeeds(f"test $(readlink -f /nix/var/nix/profiles/system) = {system('good')}", timeout=60)
          assert running() == system("good")
          server.wait_until_succeeds("test $(systemctl show fleet-rollback.service -p ActiveState --value) != activating", timeout=60)

      with subtest("status"):
          import json

          def status():
              return {m["name"]: m for m in json.loads(ops.succeed("fleet-status --json @vm"))}

          ops.succeed(f"echo '{{\"server\": \"{system('good')}\"}}' >/tmp/want.json")
          s = status()
          assert s["absent"]["state"] == "offline"
          assert s["server"]["state"] == "current" and s["server"]["failedUnits"] == [], s
          assert s["server"]["needsReboot"] is False and s["server"]["uptimeSeconds"] > 0, s
          server.execute("systemd-run --unit=doomed false; sleep 1")
          ops.succeed(f"echo '{{\"server\": \"{system('cut')}\"}}' >/tmp/want.json")
          s = status()
          assert s["server"]["state"] == "outdated" and s["server"]["failedUnits"] == ["doomed.service"], s
          print(ops.succeed("fleet-status"))

      with subtest("the next good deploy works after those"):
          ops.succeed(deploy("good", 60))
          assert running() == default() == system("good")
    '';
}
