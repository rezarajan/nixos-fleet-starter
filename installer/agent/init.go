package main

// The first program of maintenance mode, started by the kernel as /init: it puts the system
// together in memory and hands over to systemd. There is no first stage system beside this.
//
//	/modules           the drivers it needs, and the order to load them in
//	/stores            the layers (installer/default.nix), each a store in one file
//	/fleet-carry       who the machine is; /network, the network it had (both may be missing)
//
// The stores are stacked at /nix/store. Which system in there starts is `init=` on the kernel
// command line. What is done to it before it starts is what NixOS's own first stage does
// (nixpkgs, nixos-init): /etc, /run/current-system, and where the kernel finds modules and firmware.

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

const newRoot = "/sysroot"

func initMain() {
	err := boot()
	said := fmt.Sprintf("\nfleet: maintenance mode could not start: %v\nRestarting in 60 seconds.\n", err)
	fmt.Fprint(os.Stderr, said) // the last console=, a serial port; and the screen
	_ = os.WriteFile("/dev/tty0", []byte(said), 0)
	time.Sleep(60 * time.Second)
	_ = syscall.Reboot(syscall.LINUX_REBOOT_CMD_RESTART)
}

func mount(what, where, kind string, flags uintptr, options string) error {
	if err := os.MkdirAll(where, 0o755); err != nil {
		return err
	}
	if err := syscall.Mount(what, where, kind, flags, options); err != nil {
		return fmt.Errorf("mount %s at %s: %w", what, where, err)
	}
	return nil
}

func boot() error {
	for _, m := range []struct {
		what, where string
		flags       uintptr
		options     string
	}{
		{"proc", "/proc", syscall.MS_NOSUID | syscall.MS_NODEV | syscall.MS_NOEXEC, ""},
		{"sysfs", "/sys", syscall.MS_NOSUID | syscall.MS_NODEV | syscall.MS_NOEXEC, ""},
		{"devtmpfs", "/dev", syscall.MS_NOSUID, "mode=0755"},
		{"tmpfs", "/run", syscall.MS_NOSUID | syscall.MS_NODEV, "mode=0755"},
	} {
		if err := mount(m.what, m.where, m.what, m.flags, m.options); err != nil {
			return err
		}
	}
	for name, to := range map[string]string{"fd": "", "stdin": "/0", "stdout": "/1", "stderr": "/2"} {
		if err := os.Symlink("/proc/self/fd"+to, "/dev/"+name); err != nil {
			return err
		}
	}
	if err := loadModules("/modules"); err != nil {
		return err
	}
	// All of the memory may be used, not tmpfs's usual half: the install's downloads end up on the
	// disk, but the partitioning tools come before there is one.
	if err := mount("tmpfs", newRoot, "tmpfs", 0, "mode=0755,size=90%"); err != nil {
		return err
	}
	at := func(p string) string { return filepath.Join(newRoot, p) }

	// The stores, by name: 00-base, one for each extension, 90-custom. The last is on top.
	stores, err := filepath.Glob("/stores/*.squashfs")
	if err != nil || len(stores) == 0 {
		return errors.New("this image has no store")
	}
	lower := ""
	for _, file := range stores {
		dev, err := loop(file)
		if err != nil {
			return err
		}
		dir := at("/nix/.stores/" + strings.TrimSuffix(filepath.Base(file), ".squashfs"))
		if err := mount(dev, dir, "squashfs", syscall.MS_RDONLY, "threads=multi"); err != nil {
			return err
		}
		lower = dir + ":" + lower
	}
	if err := overlay(at("/nix/store"), strings.TrimSuffix(lower, ":"), at("/nix/.rw-store")); err != nil {
		return err
	}
	registration, err := os.ReadFile("/nix-path-registration")
	if err != nil {
		return err
	}
	if err := os.WriteFile(at("/nix/path-registration"), registration, 0o644); err != nil {
		return err
	}
	_ = os.Chmod(at("/nix/store"), 0o1775)

	system, err := systemToStart()
	if err != nil {
		return err
	}
	if err := prepare(system, at); err != nil {
		return err
	}
	if err := takeOver(at); err != nil {
		return err
	}

	for _, d := range []string{"/proc", "/sys", "/dev", "/run"} {
		if err := mount(d, at(d), "", syscall.MS_MOVE, ""); err != nil {
			return err
		}
	}
	if err := os.Chdir(newRoot); err != nil {
		return err
	}
	if err := syscall.Mount(".", "/", "", syscall.MS_MOVE, ""); err != nil {
		return fmt.Errorf("switch to the new root: %w", err)
	}
	if err := syscall.Chroot("."); err != nil {
		return err
	}
	if err := os.Chdir("/"); err != nil {
		return err
	}
	init := system + "/systemd/lib/systemd/systemd"
	return fmt.Errorf("start %s: %w", init, syscall.Exec(init, []string{init}, []string{"TERM=linux"}))
}

func systemToStart() (string, error) {
	b, err := os.ReadFile("/proc/cmdline")
	if err != nil {
		return "", err
	}
	system := ""
	for _, f := range strings.Fields(string(b)) {
		if v, ok := strings.CutPrefix(f, "init="); ok {
			system = strings.TrimSuffix(v, "/init")
		}
	}
	if system == "" {
		return "", errors.New("no init= on the kernel command line")
	}
	return system, nil
}

// prepare does for the system what NixOS wants done before systemd starts.
func prepare(system string, at func(string) string) error {
	b, err := os.ReadFile(at(system + "/boot.json"))
	if err != nil {
		return err
	}
	var spec struct {
		C struct {
			Env      string `json:"env_binary"`
			Sh       string `json:"sh_binary"`
			Etc      string `json:"etc_basedir"`
			EtcMeta  string `json:"etc_metadata_image"`
			Firmware string `json:"firmware"`
			Modprobe string `json:"modprobe_binary"`
		} `json:"org.nixos.nixos-init.v1"`
	}
	if err := json.Unmarshal(b, &spec); err != nil {
		return err
	}
	c := spec.C
	meta, err := loop(at(c.EtcMeta))
	if err != nil {
		return err
	}
	if err := mount(meta, "/run/nixos-etc-metadata", "erofs", syscall.MS_RDONLY|syscall.MS_NODEV|syscall.MS_NOSUID, ""); err != nil {
		return err
	}
	if err := overlay(at("/etc"), "/run/nixos-etc-metadata::"+at(c.Etc), at("/.rw-etc")); err != nil {
		return err
	}
	for _, d := range []string{"/bin", "/usr/bin", "/tmp", "/var/lib", "/root"} {
		if err := os.MkdirAll(at(d), 0o755); err != nil {
			return err
		}
	}
	_ = os.Chmod(at("/root"), 0o700)
	_ = os.Chmod(at("/tmp"), os.ModeSticky|0o777)
	for link, to := range map[string]string{
		"/run/current-system": system,
		"/run/booted-system":  system,
		at("/bin/sh"):         c.Sh,
		at("/usr/bin/env"):    c.Env,
	} {
		if to == "" {
			continue
		}
		if err := os.Symlink(to, link); err != nil {
			return err
		}
	}
	// Not every kernel has both: the defaults do until something needs a driver.
	_ = os.WriteFile("/proc/sys/kernel/modprobe", []byte(c.Modprobe), 0o644)
	_ = os.WriteFile("/sys/module/firmware_class/parameters/path", []byte(c.Firmware), 0o644)
	return nil
}

// takeOver puts the machine's identity where the system looks for it, and removes it here.
func takeOver(at func(string) string) error {
	if _, err := os.Stat("/fleet-carry"); err == nil {
		to := at(carryDir)
		if err := copyTree("/fleet-carry", to); err != nil {
			return fmt.Errorf("the machine's identity: %w", err)
		}
		if err := os.Chmod(to, 0o700); err != nil {
			return err
		}
		if state, err := os.ReadFile(to + "/tailscaled.state"); err == nil {
			if err := os.MkdirAll(at("/var/lib/tailscale"), 0o700); err != nil {
				return err
			}
			if err := os.WriteFile(at("/var/lib/tailscale/tailscaled.state"), state, 0o600); err != nil {
				return err
			}
		}
	}
	units, _ := filepath.Glob("/network/*.network")
	for _, u := range units {
		b, err := os.ReadFile(u)
		if err != nil {
			return err
		}
		if err := os.MkdirAll("/run/systemd/network", 0o755); err != nil {
			return err
		}
		if err := os.WriteFile("/run/systemd/network/"+filepath.Base(u), b, 0o644); err != nil {
			return err
		}
	}
	_ = os.RemoveAll("/fleet-carry")
	_ = os.RemoveAll("/network")
	return nil
}

func copyTree(from, to string) error {
	return filepath.Walk(from, func(p string, info os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(from, p)
		if err != nil {
			return err
		}
		dst := filepath.Join(to, rel)
		if info.IsDir() {
			return os.MkdirAll(dst, 0o700)
		}
		if !info.Mode().IsRegular() {
			return nil
		}
		b, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		return os.WriteFile(dst, b, info.Mode().Perm())
	})
}

func overlay(where, lower, rw string) error {
	for _, d := range []string{"/upper", "/work"} {
		if err := os.MkdirAll(rw+d, 0o755); err != nil {
			return err
		}
	}
	return mount("overlay", where, "overlay", syscall.MS_NODEV|syscall.MS_NOSUID|syscall.MS_RELATIME,
		"redirect_dir=on,metacopy=on,lowerdir="+lower+",upperdir="+rw+"/upper,workdir="+rw+"/work")
}

// loadModules loads the files that DIR/order names, in that order. The kernel unpacks them itself.
func loadModules(dir string) error {
	order, err := os.ReadFile(dir + "/order")
	if err != nil {
		return err
	}
	number := map[string]uintptr{"amd64": 313, "arm64": 273}[runtime.GOARCH] // finit_module
	none := []byte{0}
	for _, name := range strings.Fields(string(order)) {
		f, err := os.Open(filepath.Join(dir, name))
		if err != nil {
			return err
		}
		flags := uintptr(0)
		if !strings.HasSuffix(name, ".ko") {
			flags = 4 // MODULE_INIT_COMPRESSED_FILE
		}
		_, _, e := syscall.Syscall(number, f.Fd(), uintptr(unsafe.Pointer(&none[0])), flags)
		f.Close()
		if e != 0 && e != syscall.EEXIST {
			return fmt.Errorf("load %s: %w", name, e)
		}
	}
	return nil
}

// loop makes a file a block device, read-only, and names the device.
func loop(file string) (string, error) {
	f, err := os.Open(file)
	if err != nil {
		return "", err
	}
	defer f.Close()
	control, err := os.OpenFile("/dev/loop-control", os.O_RDWR, 0)
	if err != nil {
		return "", err
	}
	defer control.Close()
	n, _, e := syscall.Syscall(syscall.SYS_IOCTL, control.Fd(), 0x4C82, 0) // LOOP_CTL_GET_FREE
	if e != 0 {
		return "", fmt.Errorf("no loop device: %w", e)
	}
	dev := fmt.Sprintf("/dev/loop%d", n)
	d, err := os.Open(dev)
	if err != nil {
		return "", err
	}
	defer d.Close()
	// Opened read-only, so the device is too.
	if _, _, e := syscall.Syscall(syscall.SYS_IOCTL, d.Fd(), 0x4C00, f.Fd()); e != 0 { // LOOP_SET_FD
		return "", fmt.Errorf("%s as %s: %w", file, dev, e)
	}
	return dev, nil
}
