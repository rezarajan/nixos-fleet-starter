# Settings shared by every machine in this fleet. Edit before the first install.
{
  # IANA zone name, e.g. "America/Toronto", "Europe/London".
  timeZone = "CHANGE_ME";
  locale = "en_US.UTF-8";
  keyboardLayout = "us";

  # Colmena and `fleet` log in as this user. It must be an admin user with sshKeys.
  deployUser = "admin";

  # Who may decrypt the secrets (and the fleet seed, from which every machine's keys are
  # derived): your age public key, `age-keygen -y ~/.config/sops/age/keys.txt`. Then run
  # `fleet sync`, which writes .sops.yaml and creates the seed.
  secrets.admins = [
    # "age1..."
  ];

  # How machines are reached once provisioned. Fleet-wide defaults; a machine's entry in
  # hosts.nix can override any of them (e.g. `access.tailscale.enable = false;`).
  #
  #   tailscale.enable   tailnet + Tailscale SSH; rejoins with the auth key in secrets
  #   ssh.enable         OpenSSH, keys only; tailnet only unless ssh.lan = true
  #   neither            in-person only: no remote logins at all after provisioning
  #
  #   tailcat.provisioning  a second way in while `fleet` provisions a machine, on the
  #                         machine's own Tailcat address (derived from the fleet seed);
  #                         stopped and deleted once the paths above are verified
  #   tailcat.fallback      dormant break-glass server, started only when every remote
  #                         path has been down for fallbackAfter seconds (opt-in)
  #   tailcat.allowedClients  Tailcat client keys allowed to connect: run
  #                         `tailcat genkey --client --key=client-default` once, paste the
  #                         printed key here. Required if either Tailcat option is on.
  access = {
    tailscale.enable = true;
    ssh = {
      enable = false;
      lan = false;
    };
    tailcat = {
      # The relay region in every machine's Tailcat address: pick one near your machines
      # (`tailcat genkey --region=list`). Fixed, so addresses never change.
      region = null;
      provisioning = true;
      fallback = false;
      allowedClients = [
        # "nodekey:..."
      ];
    };
  };

  # Wi-Fi networks every machine joins at boot, and the fleet installer too: so a PC with no
  # network cable can be installed from a USB stick. One entry per network; the passphrase is
  # the secret `wifi-<name>` (`set-secret value wifi-office`). WPA2/WPA3-Personal only. A
  # machine can override this in hosts.nix with `machine.wifi = { };` (or its own networks).
  #
  #   ssid    the network's name, as it appears on a phone
  #   hidden  true if the network does not broadcast its name     (default: false)
  wifi = {
    # office = { ssid = "Office Wi-Fi"; };
  };

  # Every account on every machine. Add as many as you need; each is created on all
  # machines, and each one's attributes are optional except where noted.
  #
  #   description  display name                               (default: the user name)
  #   admin        sudo, and may use nix                      (default: false)
  #   sshKeys      public keys allowed to SSH in              (default: none)
  #   extraGroups  extra groups, e.g. [ "docker" ]            (default: none)
  #   password     log in with a password. The hash lives in  (default: true for regular
  #                secrets/common.yaml as `password-hash-<name>`   users, false for admins)
  #
  # Regular users cannot use sudo or nix. Admins with no password are key-only.
  users = {
    admin = {
      description = "Remote administrator";
      admin = true;
      sshKeys = [
        # "ssh-ed25519 AAAA... you@laptop"
      ];
    };

    # Example regular user. Rename it, copy it for more people, or delete it.
    user = {
      description = "Workstation user";
    };
  };
}
