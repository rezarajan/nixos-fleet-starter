# How to reach a machine that is not on your tailnet

*How-to: get the first connection to a machine you cannot reach yet, using Tailcat.*

Tailcat connects two machines through NAT and firewalls without an account or a tailnet.
Every machine has its own Tailcat address, worked out from the fleet seed and its name. So
you never have to read an address back from the machine.

For a machine with no system on it yet, a [USB stick](install-bare-metal-with-a-usb-stick.md)
is simpler. Use this guide when the machine **already has a shell** (any Linux, or an
installer) and someone can paste one command.

1. See the machine's address. It is computed offline, and nothing is announced:
   ```bash
   fleet address front-desk
   ```
2. Print the command to paste:
   ```bash
   fleet bootstrap front-desk
   ```
   It prints a few lines that save the machine's key and run `tailcat serve` with it.
3. Send that command to whoever is at the machine, **over a private channel**: it contains the
   machine's Tailcat key. They run it **as root**. It needs the `tailcat` binary
   ([downloads](https://github.com/tailscale/tailcat)). On NixOS:
   `nix run nixpkgs#tailcat -- serve …`.
4. Install or adopt. No `--via` is needed, because `fleet` already knows the address:
   ```bash
   fleet install front-desk
   ```
   The machine joins your tailnet during the install, so from then on it is reached like any
   other.

The command keeps running until the machine switches to the installer. If they close it
early, run it again: the address is the same every time.

Tailcat sends traffic through public *DERP relays* (servers that pass encrypted traffic along)
when the two sides cannot connect directly. That is slower but works.

> **Status:** implemented and built, not yet tested end to end ([#1](https://github.com/rezarajan/nixos-fleet-starter/issues/1)).
