# A machine joins a tailnet with a key issued for it, in VMs (needs KVM): `nix build .#tailscale-test`.
# Headscale stands in for Tailscale's control server; `machine` has the fleet's own modules/tailscale.nix.
#
#   join    the key `fleet` left (lib/fleet/host.nix) puts it on the tailnet, tagged, and is deleted
#   reboot  it stays, with no key and no failed unit
#   rejoin  removed from the tailnet, a new key brings it back (fleet rejoin)
{ pkgs, sops-nix }:
let
  inherit (pkgs) lib;
  cert = pkgs.runCommand "cert" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes -out $out/cert.pem -keyout $out/key.pem \
      -subj /CN=control -addext subjectAltName=DNS:control
  '';
in
pkgs.testers.runNixOSTest {
  name = "fleet-tailscale";
  node.specialArgs = {
    secretsFile = ./no-such-file; # no key is stored anywhere
    hostSecretsFile = ./no-such-file;
  };
  nodes.machine = {
    imports = [
      sops-nix.nixosModules.sops
      ../modules/options.nix
      ../modules/tailscale.nix
    ];
    fleet.timeZone = "UTC";
    services.tailscale.extraUpFlags = [ "--login-server=https://control" ];
    security.pki.certificateFiles = [ "${cert}/cert.pem" ];
  };
  nodes.control = {
    services.headscale = {
      enable = true;
      port = 8080;
      settings = {
        server_url = "https://control";
        derp.urls = [ ];
        derp.server = {
          enabled = true;
          region_id = 999;
          stun_listen_addr = "0.0.0.0:3478";
        };
        # Tailscale offers Tailscale SSH only where the policy has an ssh rule, as a fleet's does.
        policy.path = pkgs.writeText "policy.json" (
          builtins.toJSON {
            tagOwners."tag:fleet" = [ "admin@" ];
            acls = [
              {
                action = "accept";
                src = [ "*" ];
                dst = [ "*:*" ];
              }
            ];
            ssh = [
              {
                action = "accept";
                src = [ "tag:fleet" ];
                dst = [ "tag:fleet" ];
                users = [ "root" ];
              }
            ];
          }
        );
        dns.base_domain = "tailnet";
        dns.override_local_dns = false;
      };
    };
    services.nginx = {
      enable = true;
      virtualHosts.control = {
        onlySSL = true;
        sslCertificate = "${cert}/cert.pem";
        sslCertificateKey = "${cert}/key.pem";
        locations."/" = {
          proxyPass = "http://127.0.0.1:8080";
          proxyWebsockets = true;
        };
      };
    };
    networking.firewall.allowedTCPPorts = [ 443 ];
    networking.firewall.allowedUDPPorts = [ 3478 ];
  };
  testScript = ''
    import json

    start_all()
    control.wait_for_unit("headscale")
    control.wait_for_open_port(443)
    control.succeed("headscale users create admin")
    machine.wait_for_unit("multi-user.target")
    KEY = "/var/lib/fleet-tailscale/auth-key"

    def state():
        return json.loads(machine.succeed("tailscale status --json"))

    def join(): # as fleet rejoin does; fleet install leaves the key there for the first boot
        key = control.succeed("headscale preauthkeys create --tags tag:fleet").strip().splitlines()[-1]
        machine.succeed(f"install -D -m 400 /dev/stdin {KEY} <<<'{key}'")
        machine.succeed("systemctl restart tailscaled.service && systemctl restart tailscaled-autoconnect.service")
        s = state()
        assert s["BackendState"] == "Running" and s["Self"]["Tags"] == ["tag:fleet"], s
        machine.fail(f"test -e {KEY}")
        return s["Self"]["ID"]

    with subtest("without a key it waits, and nothing fails"):
        assert state()["BackendState"] == "NeedsLogin"
        machine.fail("systemctl is-failed tailscaled-autoconnect.service")

    with subtest("join"):
        first = join()

    with subtest("reboot"):
        machine.shutdown()
        machine.start()
        machine.wait_for_unit("multi-user.target")
        machine.wait_until_succeeds("tailscale status --json | grep -q '\"BackendState\": \"Running\"'")
        assert state()["Self"]["ID"] == first
        machine.fail("systemctl is-failed tailscaled-autoconnect.service")

    with subtest("rejoin"):
        control.succeed("headscale nodes delete --force -i 1")
        machine.wait_until_succeeds("tailscale status --json | grep -q '\"BackendState\": \"NeedsLogin\"'", timeout=120)
        assert join() != first
  '';
}
