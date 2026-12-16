{ config, lib, site, fleet, ... }:
let
  inherit (fleet) secretsFile;

  # Fill in the optional attributes of each user from site.nix.
  users = lib.mapAttrs (name: u: {
    description = u.description or name;
    admin = u.admin or false;
    sshKeys = u.sshKeys or [ ];
    extraGroups = u.extraGroups or [ ];
    password = u.password or (!(u.admin or false));
  }) site.users;

  usersWithPassword = lib.filterAttrs (_: u: u.password) users;
  secretName = name: "password-hash-${name}";
in
{
  assertions = [
    {
      assertion = builtins.pathExists secretsFile;
      message = ''
        The fleet's secrets file is missing (or not `git add`ed: flakes ignore untracked files).
        Create it with `set-secret`; see README.
      '';
    }
    {
      assertion = site.timeZone != "CHANGE_ME";
      message = "Set timeZone in site.nix.";
    }
    {
      assertion = !config.access.remote || (users ? ${site.deployUser} && users.${site.deployUser}.admin && users.${site.deployUser}.sshKeys != [ ]);
      message = "deployUser (${site.deployUser}) must be an admin user in site.nix with at least one SSH key, or you will be locked out.";
    }
    {
      # In person, nobody can log in with a key: some admin needs a password.
      assertion = config.access.remote || lib.any (u: u.admin && u.password) (lib.attrValues users);
      message = "This machine is in-person only (no access.tailscale or access.ssh), so at least one admin in site.nix needs `password = true`, or nobody could administer it.";
    }
  ];

  # ── Secrets (encrypted in git, decrypted on the machine with its SSH host key) ──
  sops = {
    defaultSopsFile = lib.mkIf (builtins.pathExists secretsFile) secretsFile;
    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
    # One password hash per user that logs in with a password. Needed before users exist.
    # (The Tailscale auth key is declared in tailscale.nix, only where Tailscale is on.)
    secrets = lib.mapAttrs'(name: _: lib.nameValuePair (secretName name) { neededForUsers = true; }) usersWithPassword;
  };

  # ── Users are fully declarative ────────────────────────────────────────
  # Whatever is done on a machine, accounts and passwords revert to this on every boot.
  users.mutableUsers = false;

  users.users = {
    root.hashedPassword = "!"; # root cannot log in
  }
  // lib.mapAttrs (name: u: {
    isNormalUser = true;
    inherit (u) description;
    # Regular users get no sudo and no nix, just the groups everyday hardware needs.
    extraGroups =
      [ "networkmanager" "video" "audio" "lp" "scanner" ]
      ++ lib.optional u.admin "wheel"
      ++ u.extraGroups;
    openssh.authorizedKeys.keys = u.sshKeys;
  }
  // (
    if u.password then
      { hashedPasswordFile = config.sops.secrets.${secretName name}.path; }
    else
      { hashedPassword = "!"; } # no password: SSH key (or Tailscale SSH) only
  )) users;

  # Admins may use nix and push closures (Colmena).
  nix.settings.trusted-users = lib.attrNames (lib.filterAttrs (_: u: u.admin) users);
}
