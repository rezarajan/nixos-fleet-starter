# A whole install, over the tailnet, in VMs (needs KVM, some minutes): `nix build .#image-test`.
# `laptop` runs the fleet's own programs; `control` is the tailnet's control server (Headscale), and
# the only DHCP and DNS server there is. The machines are bare: a blank disk, UEFI, and an image that
# stays first in their boot order, as the disk of a virtual machine may.
#
#   boot       it runs in memory, joins the tailnet, and shows what it is
#   cut        the laptop loses its network in the middle, and `fleet install` goes on by itself
#   gone       `fleet install` is killed; the machine goes on, and a new one finds out how far it is
#   restart    the image, though first, starts the disk; the machine is the same tailnet device
#   again      an image that could not be told (a read-only one) notices, stays off the tailnet, and
#              has the firmware start the disk
#   spent      an installed machine whose image keeps coming up stops there, and `fleet install`
#              does not erase it, not even with --yes
#   any        a machine from an image for any machine shows up, and becomes one of the fleet's,
#              although its disk is encrypted, and its power goes in the middle of that
#   network    a legacy BIOS machine with a blank disk starts from the network (iPXE), and is installed
#   wireless   a machine without a cable joins the fleet's Wi-Fi in maintenance mode (simulated radios)
#   switch     a machine that runs another Linux, with no image at all: maintenance mode is loaded
#              over what runs (kexec), at the address it has, and it is installed
{
  pkgs,
  fleet,
  host,
}:
let
  inherit (pkgs) lib;
  cert = import ./install/cert.nix pkgs;
  inherit (import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs)
    snakeOilEd25519PrivateKey
    snakeOilEd25519PublicKey
    ;
  # The programs, but for the one step that needs the repo and a network: `finish`, which Nix builds
  # once the hardware is recorded, is built already.
  programs = pkgs.runCommand "fleet-programs" { } (
    ''
      mkdir -p $out/bin
      cp ${
        lib.getExe host.imageAny.${pkgs.stdenv.hostPlatform.system}
      } ${lib.getExe host.machines} ${lib.getExe host.hosts.wireless.image} $out/bin/
    ''
    +
      lib.concatMapStrings
        (name: ''
          cp ${lib.getExe host.hosts.${name}.image} $out/bin/
          sed 's|nix run "$flake#[^"]*finish" --|${lib.getExe host.hosts.${name}.finish}|' \
            ${lib.getExe host.hosts.${name}.install} > $out/bin/fleet-install-${name}
          grep -q '^ *${lib.getExe host.hosts.${name}.finish} "' $out/bin/fleet-install-${name}
          chmod +x $out/bin/fleet-install-${name}
        '')
        [
          "testvm"
          "second"
          "third"
          "fourth"
        ]
  );
  systems = map (n: fleet.nixosConfigurations.${n}.config.system.build) [
    "testvm"
    "second"
    "third"
    "fourth"
  ];
in
pkgs.testers.runNixOSTest {
  name = "fleet-image";
  nodes.control =
    { config, ... }:
    {
      services.headscale = {
        enable = true;
        port = 8080;
        settings = {
          server_url = "https://control.test";
          derp.urls = [ ];
          derp.server = {
            enabled = true;
            region_id = 999;
            stun_listen_addr = "0.0.0.0:3478";
          };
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
                  users = [
                    "root"
                    "admin"
                  ];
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
        virtualHosts."pxe" = {
          default = true;
          root = "/srv/pxe";
        };
        virtualHosts."control.test" = {
          onlySSL = true;
          sslCertificate = "${cert}/cert.pem";
          sslCertificateKey = "${cert}/key.pem";
          locations."/" = {
            proxyPass = "http://127.0.0.1:8080";
            proxyWebsockets = true;
          };
        };
      };
      services.dnsmasq = {
        enable = true;
        settings = {
          no-resolv = true;
          interface = "eth1";
          bind-interfaces = true;
          dhcp-range = "192.168.1.100,192.168.1.200,1h";
          dhcp-host = "52:54:00:12:01:0d,set:pxe";
          dhcp-boot = "tag:pxe,http://${config.networking.primaryIPAddress}/boot.ipxe";
          address = "/control.test/${config.networking.primaryIPAddress}";
        };
      };
      networking.firewall.enable = false;
    };
  # Somebody else's Linux, as a cloud provider starts it: a blank second disk, and root's SSH key.
  nodes.cloud = {
    services.openssh.enable = true;
    users.users.root.openssh.authorizedKeys.keys = [ snakeOilEd25519PublicKey ];
    networking.firewall.enable = false;
    virtualisation.useEFIBoot = true;
    virtualisation.memorySize = 2048;
    virtualisation.emptyDiskImages = [
      {
        size = 12288;
        driveConfig.deviceExtraOpts.serial = "system";
      }
    ];
  };
  nodes.laptop = { nodes, ... }: {
    imports = [ ./install/control.nix ];
    services.tailscale.enable = true;
    services.resolved.enable = true;
    networking.hosts.${nodes.control.networking.primaryIPAddress} = [ "control.test" ];
    environment.systemPackages = [
      programs
      pkgs.age
      pkgs.git
      pkgs.jq
      pkgs.sops
    ];
    virtualisation.additionalPaths = lib.concatMap (b: [
      b.toplevel
      b.diskoScript
      b.mountScript
    ]) systems;
    virtualisation.writableStore = true;
    virtualisation.memorySize = 2048;
    virtualisation.diskSize = 4096;
    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
    nix.settings.substituters = lib.mkForce [ ];
  };
  testScript = ''
    import json, os, shutil, subprocess

    LAPTOP = "export FLEET_FLAKE=/root/repo SOPS_AGE_KEY_FILE=/root/age.key XDG_RUNTIME_DIR=/run; cd /root/repo;"

    def machine_of(name, mac, d, stick=""):
        return create_machine(" ".join([
            "${pkgs.qemu_test}/bin/qemu-system-x86_64 -enable-kvm -cpu host -m 2048 -smp 2 -vga std -machine q35",
            "-drive if=pflash,format=raw,unit=0,readonly=on,file=${pkgs.OVMF.firmware}",
            f"-drive if=pflash,format=raw,unit=1,file={d}/vars",
            stick,
            f"-drive if=none,id=disk,format=qcow2,file={d}/disk -device virtio-blk-pci,drive=disk,serial=system,bootindex=2",
            f"-netdev vde,id=net,sock={os.environ['QEMU_VDE_SOCKET_1']} -device virtio-net-pci,netdev=net,mac={mac}",
        ]), name=name)

    def bare(name, mac, image):
        """A machine with a blank disk and a stick with the image, which is first in its boot order."""
        d = os.environ.get("TMPDIR", "/tmp") + "/" + name
        os.makedirs(d, exist_ok=True)
        subprocess.check_call(["${pkgs.qemu_test}/bin/qemu-img", "create", "-q", "-f", "qcow2", f"{d}/disk", "12G"])
        shutil.copy("${pkgs.OVMF.variables}", f"{d}/vars")
        os.chmod(f"{d}/vars", 0o600)
        shutil.copy(image, f"{d}/image")
        os.chmod(f"{d}/image", 0o600)
        return machine_of(name, mac, d, f"-drive if=none,id=image,format=raw,file={d}/image -device qemu-xhci -device usb-storage,drive=image,bootindex=1"), d

    def devices():
        nodes = json.loads(control.succeed("headscale nodes list -o json"))
        return {n["given_name"]: n for n in nodes}

    def key(reusable=""):
        return control.succeed(f"headscale preauthkeys create {reusable} --tags tag:fleet").strip().splitlines()[-1]

    start_all()
    control.wait_for_unit("headscale")
    control.wait_for_open_port(443)
    control.succeed("headscale users create admin")
    laptop.wait_for_unit("multi-user.target")
    laptop.succeed(f"tailscale up --login-server=https://control.test --auth-key={key()} --hostname=laptop --ssh=false")

    # The fleet repo: a seed, and each machine's own auth key (here nobody issues one).
    laptop.succeed("cp -r --no-preserve=mode ${./install} /root/repo && age-keygen -o /root/age.key 2>/dev/null")
    laptop.succeed("cd /root/repo && git init -q && mkdir -p secrets/hosts")
    def secret(file, name, value):
        laptop.succeed(f"cd /root/repo && printf '{name}: %s\\n' '{value}' | sops encrypt --age $(age-keygen -y /root/age.key) --filename-override {file} --input-type yaml --output-type yaml /dev/stdin >{file}")
    secret("secrets/fleet.yaml", "seed", "ab" * 32)
    secret("secrets/hosts/testvm.yaml", "tailscale-auth-key", key("--reusable"))
    secret("secrets/hosts/_any.yaml", "tailscale-auth-key", key("--reusable"))

    with subtest("boot: maintenance mode, from the machine's own image"):
        laptop.succeed(LAPTOP + "fleet-image-testvm --out /tmp/shared/testvm.img >&2")
        image = str(laptop.shared_dir / "testvm.img")
        testvm, files = bare("testvm", "52:54:00:12:01:0a", image)
        testvm.start(allow_reboot=True)
        testvm.wait_for_console_text("testvm: MAINTENANCE MODE")
        laptop.wait_until_succeeds("tailscale status | grep -w testvm", timeout=120)
        first = devices()["testvm"]
        testvm.screenshot("maintenance")

    def installing():
        laptop.succeed(LAPTOP + "systemd-run --unit=install --collect --setenv=PATH=$PATH --setenv=FLEET_FLAKE --setenv=SOPS_AGE_KEY_FILE --setenv=XDG_RUNTIME_DIR --setenv=HOME=/root "
            "--working-directory=/root/repo sh -c 'fleet-install-testvm --yes --wait 600 >>/tmp/log 2>&1; echo status $? >>/tmp/log'")

    with subtest("cut: the connection is lost in the middle of the copy"):
        installing()
        laptop.wait_until_succeeds("grep -F '==> [3/6]' /tmp/log", timeout=300)
        testvm.screenshot("installing")
        laptop.block()
        laptop.wait_until_succeeds("grep 'the connection was lost' /tmp/log", timeout=200)
        laptop.unblock()
        laptop.wait_until_succeeds("grep 'connected again' /tmp/log", timeout=200)
        laptop.fail("grep '^status' /tmp/log")

    with subtest("gone: fleet install is killed, and started anew"):
        laptop.succeed("systemctl kill -s KILL install; sleep 1; cp /tmp/log /tmp/log.1; : >/tmp/log")
        installing()
        laptop.wait_until_succeeds("grep '^status' /tmp/log", timeout=900)
        output = laptop.succeed("cat /tmp/log")
        print(laptop.succeed("cat /tmp/log.1"), output)
        assert "its install has begun already" in output or "is installed already" in output, output
        assert "status 0" in output, output

    with subtest("restart: the same device, though the image is still first"):
        assert "the same tailnet device as during the install" in output, output
        now = devices()
        assert set(now) == {"laptop", "testvm"}, now
        assert now["testvm"]["id"] == first["id"] and now["testvm"]["ip_addresses"] == first["ip_addresses"], now
        laptop.succeed("ssh -o StrictHostKeyChecking=no admin@testvm 'test ! -e /etc/fleet-installer && test $(cat /etc/hostname) = testvm'")
        laptop.succeed("ssh -o StrictHostKeyChecking=no admin@testvm 'sudo test ! -e /var/lib/fleet-provision'")
        boot = laptop.succeed("ssh -o StrictHostKeyChecking=no admin@testvm cat /proc/sys/kernel/random/boot_id").strip()
        laptop.execute("ssh -o StrictHostKeyChecking=no admin@testvm sudo reboot")
        laptop.wait_until_succeeds(f"b=$(timeout 10 ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=no admin@testvm 'test ! -e /etc/fleet-installer && cat /proc/sys/kernel/random/boot_id') && test $b != {boot}", timeout=180)
        assert set(devices()) == {"laptop", "testvm"}

    with subtest("again: an image nobody could tell that it is done"):
        laptop.execute("ssh -o StrictHostKeyChecking=no admin@testvm sudo poweroff")
        testvm.wait_for_shutdown()
        shutil.copy(image, f"{files}/image")
        testvm.start(allow_reboot=True)
        testvm.wait_for_console_text("IS INSTALLED ALREADY")
        testvm.screenshot("spent")
        # It starts the disk by itself, and is the same device as ever.
        laptop.wait_until_succeeds("timeout 10 ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=no admin@testvm test ! -e /etc/fleet-installer", timeout=180)
        now = devices()
        assert set(now) == {"laptop", "testvm"}, now # issue 2: no testvm-1

    with subtest("spent: a disk that does not start, and nothing erases it"):
        lease = control.succeed("grep 52:54:00:12:01:0a /var/lib/dnsmasq/dnsmasq.leases").split()[2]
        kept = "/root/kept"
        laptop.succeed(f"ssh -o StrictHostKeyChecking=no admin@testvm 'echo yes | sudo tee {kept} && sync'")
        # The image has started the disk twice by now (at the end of the install, and just before).
        # Once more; and then it takes it that the disk does not start, and stays.
        testvm.crash()
        testvm.start(allow_reboot=True)
        testvm.wait_for_console_text("IS INSTALLED ALREADY")
        laptop.wait_until_succeeds("timeout 10 ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=no admin@testvm test ! -e /etc/fleet-installer", timeout=180)
        testvm.crash()
        testvm.start(allow_reboot=True)
        testvm.wait_for_console_text("Take the image out")
        output = laptop.fail(LAPTOP + f"fleet-install-testvm --yes --wait 90 --via ssh:{lease} 2>&1")
        assert "is installed already, but the machine started its image again" in output, output
        testvm.crash()
        testvm = machine_of("testvm", "52:54:00:12:01:0a", files) # the image taken out
        testvm.start(allow_reboot=True)
        laptop.wait_until_succeeds(f"timeout 10 ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=no admin@testvm sudo grep yes {kept}", timeout=180)
        assert set(devices()) == {"laptop", "testvm"}
        testvm.crash()

    with subtest("any: a machine that was nobody's"):
        laptop.succeed(LAPTOP + "fleet-image-any --out /tmp/shared/any.img >&2")
        other, _ = bare("other", "52:54:00:12:01:0b", str(laptop.shared_dir / "any.img"))
        other.start(allow_reboot=True)
        other.wait_for_console_text("MAINTENANCE MODE")
        laptop.wait_until_succeeds("tailscale status | grep maintenance-", timeout=120)
        print(laptop.succeed(LAPTOP + "fleet-machines"))
        laptop.wait_until_succeeds(LAPTOP + "fleet-machines --json | jq -e '.[0].status.hardware'", timeout=60)
        waiting = json.loads(laptop.succeed(LAPTOP + "fleet-machines --json"))
        assert len(waiting) == 1 and waiting[0]["status"]["hardware"]["disks"], waiting
        name = waiting[0]["name"]
        # Before it is installed too: started again, it is the same device, with the same name.
        id = devices()[name]["id"]
        other.crash()
        other.start(allow_reboot=True)
        other.wait_for_console_text("Tailnet   online")
        assert set(devices()) == {"laptop", "testvm", name} and devices()[name]["id"] == id, devices()
        first = devices()[name]
        secret("secrets/hosts/second.yaml", "tailscale-auth-key", key())
        assert waiting[0]["status"]["image"]["extensions"] == ["tools"], waiting
        laptop.succeed("mkdir -m 700 /run/typed && printf %s correct-horse >/run/typed/disk-passphrase")
        # The power goes in the middle: what lived in memory is lost, but not who it is, nor the disk.
        laptop.succeed(LAPTOP + "systemd-run --unit=second --collect --setenv=FLEET_SECRETS=/run/typed --setenv=PATH=$PATH --setenv=FLEET_FLAKE --setenv=SOPS_AGE_KEY_FILE --setenv=XDG_RUNTIME_DIR --setenv=HOME=/root "
            f"--working-directory=/root/repo sh -c 'fleet-install-second --yes --wait 600 --via tailscale:{name} >>/tmp/log2 2>&1; echo status $? >>/tmp/log2'")
        other.wait_for_console_text("[0-9]+ of [0-9]+ paths, [0-9]+ MB")
        other.crash()
        other.start(allow_reboot=True)
        laptop.wait_until_succeeds("grep -E 'taken up from an install|^status' /tmp/log2", timeout=300)
        laptop.fail("grep '^status' /tmp/log2")
        other.wait_for_console_text("Cryptography Setup.*cryptroot")
        laptop.sleep(10) # it asks without ending the line, which the test does not see
        other.send_console("correct-horse\n")
        laptop.wait_until_succeeds("grep '^status' /tmp/log2", timeout=900)
        output = laptop.succeed("cat /tmp/log2")
        print(output)
        assert "status 0" in output and "taken up from an install that was interrupted" in output, output
        now = devices()
        assert set(now) == {"laptop", "testvm", "second"} and now["second"]["id"] == first["id"], now
        other.crash()

    with subtest("network: a legacy BIOS machine, started from the network"):
        secret("secrets/hosts/fourth.yaml", "tailscale-auth-key", key("--reusable"))
        laptop.succeed(LAPTOP + "fleet-image-fourth --format pxe --out /tmp/shared/pxe >&2")
        control.succeed("mkdir -p /srv && cp -r /tmp/shared/pxe /srv/pxe && chmod -R a+rX /srv/pxe")
        d = os.environ.get("TMPDIR", "/tmp") + "/fourth"
        os.makedirs(d)
        subprocess.check_call(["${pkgs.qemu_test}/bin/qemu-img", "create", "-q", "-f", "qcow2", f"{d}/disk", "12G"])
        fourth = create_machine(" ".join([
            "${pkgs.qemu_test}/bin/qemu-system-x86_64 -enable-kvm -cpu host -m 2048 -smp 2 -vga std -machine q35",
            f"-drive if=none,id=disk,format=qcow2,file={d}/disk -device virtio-blk-pci,drive=disk,serial=system,bootindex=1",
            f"-netdev vde,id=net,sock={os.environ['QEMU_VDE_SOCKET_1']} -device virtio-net-pci,netdev=net,mac=52:54:00:12:01:0d,bootindex=2",
        ]), name="fourth")
        fourth.start(allow_reboot=True)
        fourth.wait_for_console_text("fourth: MAINTENANCE MODE")
        laptop.wait_until_succeeds("tailscale status | grep -w fourth", timeout=120)
        first = devices()["fourth"]
        output = laptop.succeed(LAPTOP + "fleet-install-fourth --yes --wait 600 2>&1", timeout=900)
        print(output)
        assert "the same tailnet device as during the install" in output, output
        assert devices()["fourth"]["id"] == first["id"], devices()
        laptop.succeed("ssh -o StrictHostKeyChecking=no admin@fourth 'test ! -e /sys/firmware/efi && test ! -e /etc/fleet-installer'")
        fourth.crash()

    with subtest("wireless: a machine without a cable"):
        secret("secrets/common.yaml", "wifi-office", "correct horse")
        secret("secrets/hosts/wireless.yaml", "tailscale-auth-key", key())
        laptop.succeed(LAPTOP + "fleet-image-wireless --out /tmp/shared/wireless.img >&2")
        shutil.copy(str(laptop.shared_dir / "wireless.img"), d + "/image")
        os.chmod(d + "/image", 0o600)
        wireless = create_machine(" ".join([
            "${pkgs.qemu_test}/bin/qemu-system-x86_64 -enable-kvm -cpu host -m 2048 -smp 2 -vga std -machine q35 -nic none",
            f"-drive if=virtio,format=raw,file={d}/image",
        ]), name="wireless")
        wireless.start()
        wireless.wait_for_console_text("Network   wlan.*10[.]9[.]8[.]", timeout=180)
        wireless.crash()

    with subtest("switch: a machine that runs another Linux"):
        secret("secrets/hosts/third.yaml", "tailscale-auth-key", key())
        laptop.succeed("install -m 600 ${snakeOilEd25519PrivateKey} /run/key && ssh-agent -a /run/agent && SSH_AUTH_SOCK=/run/agent ssh-add /run/key")
        cloud.wait_for_unit("sshd.service")
        address = cloud.succeed("ip -j -4 addr show eth1 | ${lib.getExe pkgs.jq} -r '.[0].addr_info[0].local'").strip()
        laptop.succeed(LAPTOP + "systemd-run --unit=third --collect --setenv=SSH_AUTH_SOCK=/run/agent --setenv=PATH=$PATH --setenv=FLEET_FLAKE --setenv=SOPS_AGE_KEY_FILE --setenv=XDG_RUNTIME_DIR --setenv=HOME=/root "
            f"--working-directory=/root/repo sh -c 'fleet-install-third --yes --wait 600 --via ssh:{address} >>/tmp/log3 2>&1; echo status $? >>/tmp/log3'")
        laptop.wait_until_succeeds("grep -E 'in maintenance mode$|^status' /tmp/log3", timeout=400)
        print(laptop.succeed("cat /tmp/log3"))
        laptop.fail("grep '^status' /tmp/log3")
        laptop.wait_until_succeeds("tailscale status | grep -w third", timeout=120)
        first = devices()["third"]
        # The test's own machine cannot start from its disk: its restart ends it, and one that can goes on.
        cloud.wait_for_shutdown()
        d = os.environ.get("TMPDIR", "/tmp") + "/third"
        os.makedirs(d)
        shutil.copy(f"{cloud.state_dir}/empty0.qcow2", f"{d}/disk")
        shutil.copy(f"{cloud.state_dir}/cloud-efi-vars.fd", f"{d}/vars")
        third = machine_of("third", "52:54:00:12:01:0c", d)
        third.start(allow_reboot=True)
        laptop.wait_until_succeeds("grep '^status' /tmp/log3", timeout=600)
        output = laptop.succeed("cat /tmp/log3")
        print(output)
        assert "status 0" in output and "the same tailnet device as during the install" in output, output
        assert devices()["third"]["id"] == first["id"], devices()
        third.crash()
  '';
}
