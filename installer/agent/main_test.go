package main

import (
	"bytes"
	"encoding/hex"
	"io"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func mac(s string) net.HardwareAddr { m, _ := net.ParseMAC(s); return m }

// A bridge with a static address over a card, a card with a DHCP lease, and a container network.
func TestNetworkUnits(t *testing.T) {
	links := []net.Interface{
		{Index: 1, Name: "lo", Flags: net.FlagLoopback},
		{Index: 2, Name: "eno1", HardwareAddr: mac("aa:00:00:00:00:01")},
		{Index: 3, Name: "br0", HardwareAddr: mac("aa:00:00:00:00:01")},
		{Index: 4, Name: "eno2", HardwareAddr: mac("aa:00:00:00:00:02")},
		{Index: 5, Name: "docker0", HardwareAddr: mac("aa:00:00:00:00:03")},
	}
	pre := netip.MustParsePrefix
	addrs := []address{
		{3, pre("203.0.113.10/24"), true, true},
		{3, pre("fe80::1/64"), true, false},
		{4, pre("10.0.0.7/24"), false, true},
		{5, pre("172.17.0.1/16"), true, true},
	}
	routes := []route{
		{link: 3, gateway: netip.MustParseAddr("203.0.113.1"), onlink: true},
		{link: 3, dst: pre("10.9.0.0/16"), gateway: netip.MustParseAddr("203.0.113.2"), metric: 5},
	}
	got := networkUnits(links, func(l net.Interface) bool { return strings.HasPrefix(l.Name, "eno") }, addrs, routes, []string{"9.9.9.9"})
	want := map[string]string{
		"10-aa0000000001.network": `[Match]
MACAddress=aa:00:00:00:00:01
Kind=!*

[Network]
DHCP=yes
IPv6AcceptRA=yes
LLDP=yes
Address=203.0.113.10/24
DNS=9.9.9.9

[Route]
Destination=0.0.0.0/0
Gateway=203.0.113.1
GatewayOnLink=yes

[Route]
Destination=10.9.0.0/16
Gateway=203.0.113.2
Metric=5
`,
		"10-aa0000000002.network": `[Match]
MACAddress=aa:00:00:00:00:02
Kind=!*

[Network]
DHCP=yes
IPv6AcceptRA=yes
LLDP=yes

[DHCPv4]
RequestAddress=10.0.0.7
`,
	}
	if len(got) != len(want) {
		t.Fatalf("got %d units: %v", len(got), got)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s:\n%s\nwant:\n%s", k, got[k], v)
		}
	}
}

func TestNameservers(t *testing.T) {
	got := nameservers("# x\nnameserver 127.0.0.53\nnameserver 100.100.100.100\nnameserver fd7a:115c:a1e0::53\nnameserver 10.0.0.1\nsearch lan\n")
	if len(got) != 1 || got[0] != "10.0.0.1" {
		t.Fatal(got)
	}
}

// The kernel's own format, as cpio reads it.
func TestPack(t *testing.T) {
	dir := t.TempDir()
	os.MkdirAll(filepath.Join(dir, "fleet-carry"), 0o700)
	os.WriteFile(filepath.Join(dir, "fleet-carry", "hostname"), []byte("pc\n"), 0o600)
	os.WriteFile(filepath.Join(dir, "empty"), nil, 0o644)
	var b bytes.Buffer
	if err := pack(&b, dir); err != nil {
		t.Fatal(err)
	}
	if _, err := exec.LookPath("cpio"); err != nil {
		t.Skip("no cpio")
	}
	to := t.TempDir()
	c := exec.Command("sh", "-c", "gzip -d | cpio -idm --quiet")
	c.Dir, c.Stdin = to, &b
	if out, err := c.CombinedOutput(); err != nil {
		t.Fatalf("%v: %s", err, out)
	}
	got, err := os.ReadFile(filepath.Join(to, "fleet-carry", "hostname"))
	if err != nil || string(got) != "pc\n" {
		t.Fatal(string(got), err)
	}
	if i, err := os.Stat(filepath.Join(to, "fleet-carry")); err != nil || i.Mode().Perm() != 0o700 {
		t.Fatal(i, err)
	}
}

const menu = `timeout: 3

/Maintenance mode
    protocol: linux
    path: boot():/bzImage
    cmdline: init=/x console=tty0

/With a shell
    protocol: linux
    cmdline: init=/x fleet.shell

/Install again, although it is installed
    protocol: linux
    cmdline: init=/x fleet.again
`

func TestSpentMenu(t *testing.T) {
	want := `timeout: 3

/pc's own disk
    protocol: efi
    path: guid(1-2):/EFI/limine/BOOTX64.EFI

/Install again: Maintenance mode
    protocol: linux
    path: boot():/bzImage
    cmdline: init=/x console=tty0 fleet.again

/Install again: With a shell
    protocol: linux
    cmdline: init=/x fleet.shell fleet.again
`
	got := spentMenu(menu, "pc", "    protocol: efi\n    path: guid(1-2):/EFI/limine/BOOTX64.EFI\n")
	if got != want {
		t.Fatalf("got:\n%s", got)
	}
	if again := spentMenu(got, "pc", "x"); again != got {
		t.Fatalf("not the same the second time:\n%s", again)
	}
}

func TestMachineID(t *testing.T) {
	for _, s := range []string{"", "00000000-0000-0000-0000-000000000000", "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF", "To Be Filled By O.E.M.",
		"03000200-0400-0500-0006-000700080009", "Default string", "System Serial Number", "00020003-0004-0005-0006-000700080009", "System Serial Number: Not Specified"} {
		if plausibleID(s) {
			t.Errorf("%q names no machine", s)
		}
	}
	if s := "4c4c4544-0042-3510-8054-b7c04f4e3332"; !plausibleID(s) || shortID(s) != shortID(strings.ToUpper(s)) || len(shortID(s)) != 8 {
		t.Error(s)
	}
}

func inTemp(t *testing.T) {
	r, c, m := runDir, carryDir, mnt
	runDir, carryDir, mnt = t.TempDir(), t.TempDir(), t.TempDir()
	t.Cleanup(func() { runDir, carryDir, mnt = r, c, m })
}

// Whoever follows goes on where it was, and is told what is wanted of it.
func TestFollow(t *testing.T) {
	inTemp(t)
	if got := follow(io.Discard, 0, "pc"); got != followIdle {
		t.Fatal(got)
	}
	os.WriteFile(file("log"), []byte("one\ntwo\n"), 0o600)
	writeState(State{Stage: disk, Host: "pc"})
	go func() {
		time.Sleep(700 * time.Millisecond)
		f, _ := os.OpenFile(file("log"), os.O_APPEND|os.O_WRONLY, 0)
		f.WriteString("three\n")
		f.Close()
		writeState(State{Stage: reboot, Host: "pc"})
	}()
	var b bytes.Buffer
	if got := follow(&b, 4, "pc"); got != followReboot || b.String() != "two\nthree\n" {
		t.Fatal(got, b.String())
	}
	b.Reset()
	writeState(State{Stage: disk, Host: "pc", Failed: true, Error: "no"})
	if got := follow(&b, 9999, "pc"); got != followFailed || b.String() != "one\ntwo\nthree\n" {
		t.Fatal(got, b.String()) // the machine restarted: its log is a new one
	}
}

func TestProgress(t *testing.T) {
	inTemp(t)
	p := Plan{Closure: []Path{{"/nix/store/a", 10, true}, {"/nix/store/b", 5, true}, {"/nix/store/c", 1, false}}}
	os.MkdirAll(filepath.Join(mnt, "nix/store/a"), 0o755)
	if n, b, total := have(p); n != 1 || b != 10 || total != 16 {
		t.Fatal(n, b, total)
	}
	e := engine{Plan: p}
	if got := e.missing(true); len(got) != 1 || got[0] != "/nix/store/b" {
		t.Fatal(got)
	}
}

func machine() Machine {
	return Machine{Hostname: "maintenance-1a2b3c4d", Hardware: Hardware{Model: "QEMU", CPU: "x", Cores: 4, Memory: 4e9, Disks: []Disk{{"/dev/vda", "", 20e9, ""}}},
		Links: []Link{{Name: "eth0", Up: true, Addresses: []string{"10.0.0.5/24"}}}, Gateway: "10.0.0.1",
		Tailnet: Tailnet{State: "Running", Seen: true, Name: "maintenance-1a2b3c4d", IPs: []string{"100.64.0.9"}}, Tailcat: Tailcat{true, "tcABC"}, Boot: "uefi"}
}

func TestScreen(t *testing.T) {
	show := func(m Machine, w, h int) string {
		lines := screen(m, []string{"==> hello", "world"}, w, h)
		if len(lines) > h {
			t.Errorf("%d lines on a screen of %d", len(lines), h)
		}
		for i := range lines {
			lines[i] = clean(lines[i])
			if n := len([]rune(lines[i])); n > w {
				t.Errorf("%d characters on a line of %d: %s", n, w, lines[i])
			}
		}
		return strings.Join(lines, "\n")
	}
	has := func(s string, want ...string) {
		t.Helper()
		for _, w := range want {
			if !strings.Contains(s, w) {
				t.Errorf("no %q in:\n%s", w, s)
			}
		}
	}
	m := machine()
	has(show(m, 100, 30), "MAINTENANCE MODE", "10.0.0.5/24", "100.64.0.9", "tcABC", "/dev/vda  20.0 GB", "world",
		"fleet install <machine> --via tailscale:maintenance-1a2b3c4d")
	m.For = "pc"
	has(show(m, 100, 30), "fleet install pc")
	m.Install = State{Stage: copying, Host: "pc"}
	m.Paths, m.PathsAll, m.Bytes, m.BytesAll = 5, 10, 5e8, 1e9
	has(show(m, 100, 30), "INSTALLING pc   3/6 copy", "[###############...............]  5 of 10 paths, 500 MB of 1.0 GB")
	m.Install = State{Stage: disk, Host: "pc", Failed: true, Error: "no such disk"}
	has(show(m, 100, 30), "INSTALLING pc STOPPED", "no such disk")
	m.Install = State{Stage: spent, Host: "pc"}
	has(show(m, 100, 30), "pc IS INSTALLED ALREADY")
	show(m, 40, 10)
	show(Machine{}, 80, 24)
}

func TestClean(t *testing.T) {
	if got := clean("a\rb\x1b[31mred\x1b[0m\x07"); got != "bred" {
		t.Fatalf("%q", got)
	}
}

// The same image on the same machine is the same device; anything else is another.
func TestMachineKey(t *testing.T) {
	a := machineKey("s", "m")
	if a != machineKey("s", "m") || a == machineKey("s", "n") || a == machineKey("t", "m") || len(a) != len("privkey:")+64 {
		t.Error(a)
	}
}

// The firmware is told to start the disk, but not for ever if that brings the image back.
func TestStartNext(t *testing.T) {
	v := efivars
	efivars = t.TempDir()
	t.Cleanup(func() { efivars = v })
	os.WriteFile(filepath.Join(efivars, "Boot0000"+efiGlobal), append([]byte{7, 0, 0, 0}, loadOption("Other", partition{guid: make([]byte, 16)}, "a")...), 0o600)
	guid, err := guidBytes("00112233-4455-6677-8899-aabbccddeeff")
	if err != nil || hex.EncodeToString(guid) != "33221100554477668899aabbccddeeff" {
		t.Fatalf("%x %v", guid, err)
	}
	p := partition{number: 1, start: 2048, size: 4096, guid: guid}
	now := time.Unix(1_000_000, 0)
	for range maxStarts {
		if err := startNext(p, "EFI/limine/BOOTX64.EFI", now); err != nil {
			t.Fatal(err)
		}
	}
	if b, _ := os.ReadFile(filepath.Join(efivars, "BootNext"+efiGlobal)); hex.EncodeToString(b) != "070000000100" {
		t.Errorf("BootNext is %x", b)
	}
	if b, _ := os.ReadFile(filepath.Join(efivars, "Boot0001"+efiGlobal)); !strings.HasPrefix(entryTitle(b), ourEntry+"1000000") {
		t.Errorf("the title is %q", entryTitle(b))
	}
	if startNext(p, "x", now.Add(time.Minute)) == nil {
		t.Error("it goes on for ever")
	}
	if err := startNext(p, "x", now.Add(3*time.Hour)); err != nil {
		t.Error(err)
	}
}

// A word to erase is for one boot of the machine.
func TestMayErase(t *testing.T) {
	b := bootID
	bootID = func() string { return "now" }
	t.Cleanup(func() { bootID = b })
	for word, want := range map[string]bool{"": false, "before": false, "now": true} {
		if (Plan{Erase: word}).mayErase() != want {
			t.Error(word)
		}
	}
	inTemp(t)
	writeState(State{Stage: spent, Host: "pc"})
	if err := begin(strings.NewReader(`{"host":"pc","system":"s","disko":"d","erase":"now"}`)); err == nil {
		t.Error("it installs over an installed system")
	}
	writeState(State{Stage: copying, Host: "other"})
	if got := follow(io.Discard, 0, "pc"); got != followFailed {
		t.Error("it follows the install of another machine")
	}
}
