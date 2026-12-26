package main

// At boot, before anything answers on the network: the machine's name, and whether the image it
// booted has already done its work here.
//
// An image installs a machine once. When the machine boots it again (the stick was left in, or a
// virtual machine tries its image first), it must not come back as an installer: it would join
// the tailnet as a second device beside the installed system's, under a name like `pc-1`. Every
// image has an id, and an install leaves that id on the disk, in /boot; so the image recognises
// the machine. A new image has a new id, and installs it again.

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"time"
)

const (
	marker     = "fleet-installed"
	imageLabel = "FLEETBOOT"
	againFlag  = "fleet.again" // on the kernel command line: install it again all the same
)

func identity() error {
	if err := os.MkdirAll(runDir, 0o700); err != nil {
		return err
	}
	_ = exec.Command("udevadm", "settle", "--timeout=30").Run()
	machine := machineID()
	name := carried("hostname")
	if name == "" {
		name = "maintenance-" + or(machine, "x"+rand.Text()[:8])
	}
	if err := syscall.Sethostname([]byte(name)); err != nil {
		return err
	}
	// A machine that nothing tells apart from others is a new device each time: better than two
	// machines that are one.
	if seed := carried("machine-seed"); seed != "" && machine != "" {
		if err := sameDevice(seed, machine); err != nil {
			return err
		}
	}
	id := carried("image-id")
	cmdline, _ := os.ReadFile("/proc/cmdline")
	if id == "" || strings.Contains(" "+strings.TrimSpace(string(cmdline))+" ", " "+againFlag+" ") {
		return nil
	}
	host, on := installedBy(id)
	if on == "" {
		return nil
	}
	fmt.Printf("%s was installed from this image already (%s)\n", host, on)
	state := State{Stage: spent, Host: host}
	if err := startInstalled(on); err != nil {
		fmt.Printf("its disk is not started from here: %v\n", err)
	} else {
		state.Starting = true
		if err := os.WriteFile(file("start-disk"), nil, 0o600); err != nil { // fleet-start-disk.service
			return err
		}
	}
	if err := writeState(state); err != nil {
		return err
	}
	return os.WriteFile(file("spent"), nil, 0o600) // tailscaled does not start then (maintenance.nix)
}

// sameDevice: this system forgets everything when it restarts, and would join the tailnet as a new
// device each time (pc, pc-1, pc-2...). To the tailnet a device is its machine key, so that is not left to
// chance: it is made from a secret (carry.nix: one of the fleet's for this machine, or the image's if that is
// for any) and this hardware. So the same machine is the same device, and one image for many
// machines is as many devices.
func sameDevice(seed, machine string) error {
	state := "/var/lib/tailscale/tailscaled.state"
	if exists(state) {
		return nil
	}
	b, err := json.Marshal(map[string][]byte{"_machinekey": []byte(machineKey(seed, machine))})
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(state), 0o700); err != nil {
		return err
	}
	return os.WriteFile(state, b, 0o600)
}

// machineKey: a Curve25519 private key, as Tailscale writes it.
func machineKey(seed, machine string) string {
	h := hmac.New(sha256.New, []byte(seed))
	h.Write([]byte("fleet/tailscale-machine/" + machine))
	k := h.Sum(nil)
	k[0] &= 248
	k[31] = k[31]&127 | 64
	return "privkey:" + hex.EncodeToString(k)
}

// machineID: the same for this machine at every boot, and for no other. From its firmware's id,
// or else its network cards; "" if
// nothing tells it apart.
func machineID() string {
	for _, f := range []string{"product_uuid", "product_serial", "board_serial"} {
		b, err := os.ReadFile("/sys/class/dmi/id/" + f)
		if s := strings.TrimSpace(string(b)); err == nil && plausibleID(s) {
			return shortID(s)
		}
	}
	// The lowest address, as cards come up in any order; and their drivers may take a while.
	for range 15 {
		var cards []string
		links, _ := net.Interfaces()
		for _, l := range links {
			// 0: the card's own address, not one made up at this boot. And a card, not lo.
			if len(l.HardwareAddr) == 6 && read("/sys/class/net/"+l.Name+"/addr_assign_type") == "0" && exists("/sys/class/net/"+l.Name+"/device") {
				cards = append(cards, l.HardwareAddr.String())
			}
		}
		if len(cards) > 0 {
			return shortID(slices.Min(cards))
		}
		time.Sleep(time.Second)
	}
	return ""
}

// Some firmware has no id of its own, and says so in one of many ways.
var noID = regexp.MustCompile(`(?i)^[0f\-]*$|^(03000200-0400-0500|00020003-0004-0005)-0006-000700080009$|system serial|serial number|to be filled|default|not |none|n/a|123456`)

func plausibleID(s string) bool { return !noID.MatchString(s) }

func shortID(s string) string {
	h := sha256.Sum256([]byte("fleet/maintenance/" + strings.ToLower(s)))
	return hex.EncodeToString(h[:4])
}

type blockDevice struct {
	Name     string        `json:"name"`
	Type     string        `json:"type"`
	FSType   string        `json:"fstype"`
	Label    string        `json:"label"`
	Size     int64         `json:"size"`
	Model    string        `json:"model"`
	Tran     string        `json:"tran"`
	PartUUID string        `json:"partuuid"`
	PTUUID   string        `json:"ptuuid"`
	Mounts   []string      `json:"mountpoints"`
	Children []blockDevice `json:"children"`
}

func blockDevices() []blockDevice {
	out, err := exec.Command("lsblk", "-Jbpo", "NAME,TYPE,FSTYPE,LABEL,SIZE,MODEL,TRAN,PARTUUID,PTUUID,MOUNTPOINTS").Output()
	if err != nil {
		return nil
	}
	var v struct {
		Blockdevices []blockDevice `json:"blockdevices"`
	}
	_ = json.Unmarshal(out, &v)
	return v.Blockdevices
}

func walk(list []blockDevice, f func(blockDevice)) {
	for _, d := range list {
		f(d)
		walk(d.Children, f)
	}
}

// installedBy: which machine this image left on a disk here, and on which partition. The marker
// is on a file system that is never encrypted, as the boot loader reads it.
func installedBy(id string) (host, on string) {
	dir, err := os.MkdirTemp("", "boot")
	if err != nil {
		return "", ""
	}
	defer os.Remove(dir)
	walk(blockDevices(), func(d blockDevice) {
		if on != "" || d.Label == imageLabel || (d.FSType != "vfat" && d.FSType != "ext4") {
			return
		}
		opts := "ro"
		if d.FSType == "ext4" {
			opts = "ro,noload" // not even its journal is replayed
		}
		if exec.Command("mount", "-t", d.FSType, "-o", opts, d.Name, dir).Run() != nil {
			return
		}
		defer func() { _ = exec.Command("umount", dir).Run() }()
		for _, p := range []string{marker, "boot/" + marker} {
			b, err := os.ReadFile(filepath.Join(dir, p))
			if f := strings.Fields(string(b)); err == nil && len(f) == 2 && f[0] == id {
				host, on = f[1], d.Name
			}
		}
	})
	return host, on
}

// startInstalled: have the machine's own system start at the next restart.
func startInstalled(dev string) error {
	dir, err := os.MkdirTemp("", "boot")
	if err != nil {
		return err
	}
	defer os.Remove(dir)
	if out, err := exec.Command("mount", "-o", "ro", dev, dir).CombinedOutput(); err != nil {
		return fmt.Errorf("%s", strings.TrimSpace(string(out)))
	}
	defer func() { _ = exec.Command("umount", dir).Run() }()
	return startDisk(func(d blockDevice) bool { return d.Name == dev }, dir)
}

// markInstalled: the other end of installedBy, at the end of an install.
func markInstalled(host string) error {
	id := carried("image-id")
	if id == "" {
		return nil
	}
	return os.WriteFile(filepath.Join(mnt, "boot", marker), []byte(id+" "+host+"\n"), 0o644)
}

// spendImage: from now on the image, while it is still plugged in, starts the machine's own disk.
// Only an image made for this one machine: one that installs any machine goes on to the next. An
// image that cannot be written (a CD) is still recognised by the marker above.
func spendImage(host string) error {
	if carried("image-id") == "" || carried("hostname") == "" {
		return nil
	}
	dev := "/dev/disk/by-label/" + imageLabel
	if !exists(dev) {
		return nil // taken out already
	}
	entry, err := diskEntry()
	if err != nil {
		return err
	}
	dir, err := os.MkdirTemp("", "image")
	if err != nil {
		return err
	}
	defer os.Remove(dir)
	if out, err := exec.Command("mount", "-t", "vfat", "-o", "rw", dev, dir).CombinedOutput(); err != nil {
		return fmt.Errorf("%s", strings.TrimSpace(string(out)))
	}
	defer func() { _ = exec.Command("umount", dir).Run() }()
	conf := filepath.Join(dir, "limine.conf")
	b, err := os.ReadFile(conf)
	if err != nil {
		return err
	}
	return os.WriteFile(conf, []byte(spentMenu(string(b), host, entry)), 0o644)
}

// spentMenu: the image's boot menu with the machine's disk first, and what was there after it.
func spentMenu(conf, host, entry string) string {
	if strings.Contains(conf, "'s own disk") {
		return conf
	}
	var head, rest []string
	skip := false // it has an entry to install again already: every entry is one now
	for _, l := range strings.Split(conf, "\n") {
		t := strings.TrimSpace(l)
		switch {
		case len(rest) == 0 && !strings.HasPrefix(t, "/"):
			head = append(head, l)
			continue
		case strings.HasPrefix(t, "/"):
			if skip = strings.HasPrefix(t, "/Install again"); skip {
				continue
			}
			l = "/Install again: " + strings.TrimPrefix(t, "/")
		case strings.HasPrefix(t, "cmdline:"):
			l += " " + againFlag
		}
		if !skip {
			rest = append(rest, l)
		}
	}
	return strings.Join(head, "\n") + "\n/" + host + "'s own disk\n" + entry + "\n" + strings.Join(rest, "\n")
}

// partitionWith: the partition that is a file system, or that a mirror with it is on; and the ID of
// its disk's partition table.
func partitionWith(it func(blockDevice) bool) (part blockDevice, table string) {
	var find func([]blockDevice, string)
	find = func(list []blockDevice, ptuuid string) {
		for _, d := range list {
			if d.PTUUID != "" {
				ptuuid = d.PTUUID
			}
			here := false
			walk([]blockDevice{d}, func(x blockDevice) { here = here || it(x) })
			if here && d.PartUUID != "" && part.PartUUID == "" {
				part, table = d, ptuuid
			}
			find(d.Children, ptuuid)
		}
	}
	find(blockDevices(), "")
	return part, table
}

// loaderIn: the boot loader's file in a /boot: where each puts itself, and then the place firmware
// looks by default.
func loaderIn(boot string) string {
	for _, p := range []string{"EFI/limine/BOOT*.EFI", "EFI/systemd/systemd-boot*.efi", "EFI/NixOS*/grub*.efi", "EFI/BOOT/BOOT*.EFI"} {
		if m, _ := filepath.Glob(filepath.Join(boot, p)); len(m) > 0 {
			rel, _ := filepath.Rel(boot, m[0])
			return rel
		}
	}
	return ""
}

// newBoot: the /boot just installed.
func newBoot(d blockDevice) bool {
	for _, m := range d.Mounts {
		if m == filepath.Join(mnt, "boot") {
			return true
		}
	}
	return false
}

// diskEntry: a Limine menu entry that starts the boot loader just installed under /mnt/boot.
func diskEntry() (string, error) {
	part, table := partitionWith(newBoot)
	if part.PartUUID == "" {
		return "", fmt.Errorf("/boot is not a partition of its own")
	}
	if !exists("/sys/firmware/efi") {
		return "    protocol: bios\n    gpt_guid: " + table + "\n", nil
	}
	file := loaderIn(filepath.Join(mnt, "boot"))
	if file == "" {
		return "", fmt.Errorf("no boot loader in /boot/EFI")
	}
	return "    protocol: efi\n    path: guid(" + part.PartUUID + "):/" + file + "\n", nil
}
