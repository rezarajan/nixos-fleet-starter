"""fleet-derive: every per-host key, derived from the fleet seed.

    fleet-derive <host> <identity-generation> <tailcat-generation> <tailcat-region> <outdir>

The fleet seed (hex) is read from stdin, never from the command line. For the same seed,
host and generations, the keys are always the same, so a machine's identity and its Tailcat
address can be recomputed at any time and nothing per host has to be stored. Bumping a
generation in the config rotates that key.

Writes into <outdir> (which must exist, owner-only):
    ssh_host_ed25519_key(.pub)    the machine's identity: decrypts its secrets (sops/age)
    provision_key(.pub)           SSH key for logging in through the first-mile Tailcat server
    machine-seed                  its tailnet device while it is installed (installer/agent/identity.go)
    tailcat/server.private.json   the machine's Tailcat server key (fixed relay region)
    tailcat/client.private.json   the fleet's Tailcat client key (the same for every host),
    tailcat/client.pub            and its public key: the client `fleet` connects with
"""

import hashlib
import hmac
import json
import os
import sys

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey

VERSION = "fleet/v1"


def derive(seed: bytes, purpose: str, host: str, generation: str) -> bytes:
    label = f"{VERSION}/{purpose}/{host}/{generation}".encode()
    return hmac.new(seed, label, hashlib.sha256).digest()


def write(path: str, data: bytes, mode: int) -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    with os.fdopen(fd, "wb") as f:
        f.write(data)
    os.chmod(path, mode)


def write_ssh_key(path: str, secret: bytes, comment: str) -> None:
    key = Ed25519PrivateKey.from_private_bytes(secret)
    private = key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.OpenSSH,
        serialization.NoEncryption(),
    )
    public = key.public_key().public_bytes(
        serialization.Encoding.OpenSSH, serialization.PublicFormat.OpenSSH
    )
    write(path, private, 0o600)
    write(path + ".pub", public + b" " + comment.encode() + b"\n", 0o644)


def main() -> None:
    if len(sys.argv) != 6:
        sys.exit(__doc__)
    host, identity_gen, tailcat_gen, region, outdir = sys.argv[1:]
    seed = bytes.fromhex(sys.stdin.read().strip())
    if len(seed) < 32:
        sys.exit("fleet-derive: the fleet seed must be at least 32 bytes")

    write_ssh_key(
        os.path.join(outdir, "ssh_host_ed25519_key"),
        derive(seed, "identity", host, identity_gen),
        host,
    )
    write_ssh_key(
        os.path.join(outdir, "provision_key"),
        derive(seed, "provision", host, tailcat_gen),
        f"fleet-provision-{host}",
    )

    write(
        os.path.join(outdir, "machine-seed"),
        derive(seed, "tailscale-machine", host, identity_gen).hex().encode() + b"\n",
        0o600,
    )

    # Tailcat recomputes the public parts from Private; PSK and region are part of the
    # address, so they are fixed too.
    os.makedirs(os.path.join(outdir, "tailcat"), mode=0o700, exist_ok=True)
    key = {
        "Private": "privkey:" + derive(seed, "tailcat", host, tailcat_gen).hex(),
        "Public": {
            "PresharedKey": "psk:" + derive(seed, "tailcat-psk", host, tailcat_gen).hex(),
            "RegionID": int(region),
        },
    }
    write(
        os.path.join(outdir, "tailcat", "server.private.json"),
        json.dumps(key).encode(),
        0o600,
    )

    # The client `fleet` connects with: one per fleet, so whoever holds the seed can connect.
    client = derive(seed, "tailcat-client", "fleet", "1")
    public = X25519PrivateKey.from_private_bytes(client).public_key().public_bytes(
        serialization.Encoding.Raw, serialization.PublicFormat.Raw
    )
    write(
        os.path.join(outdir, "tailcat", "client.private.json"),
        json.dumps({"Private": "privkey:" + client.hex()}).encode(),
        0o600,
    )
    write(os.path.join(outdir, "tailcat", "client.pub"), b"nodekey:" + public.hex().encode() + b"\n", 0o644)


if __name__ == "__main__":
    main()
