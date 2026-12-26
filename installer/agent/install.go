package main

// The install, carried out by the machine itself. `fleet install` hands over a plan and watches;
// if it goes away (its network drops, its lid closes) the machine goes on. It needs that computer
// for one thing: the store paths no binary cache has. For those it waits.
//
// Every stage first looks at what is there, so a plan can be started again at any time, and only
// what is missing is done.

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

const unit = "fleet-install.service"

// Exit statuses of `follow` (and of ssh, when the connection drops: 255).
const (
	followReboot = 0
	followCopy   = 10 // it waits for the paths no cache has
	followFailed = 11
	followIdle   = 12 // no install here
)

func active() bool {
	out, _ := exec.Command("systemctl", "show", unit, "-p", "ActiveState", "--value").Output()
	s := strings.TrimSpace(string(out))
	return s == "active" || s == "activating"
}

func begin(in io.Reader) error {
	var p Plan
	if err := json.NewDecoder(in).Decode(&p); err != nil {
		return fmt.Errorf("the plan: %w", err)
	}
	if p.Host == "" || p.System == "" || p.Disko == "" {
		return errors.New("the plan names no host, system or disk script")
	}
	s := readState()
	if s.Stage == spent {
		return fmt.Errorf("%s is installed already, and the image was started again: take it out, and restart", s.Host)
	}
	running := active()
	if s.Host != "" && s.Host != p.Host && running {
		return fmt.Errorf("it is being installed as %s", s.Host)
	}
	// The word given for this very disk script still holds when the install is taken up again.
	if old, err := readPlan(); err == nil && p.Erase == "" && old.Host == p.Host && old.Disko == p.Disko {
		p.Erase = old.Erase
	}
	if running {
		if s.System == p.System && s.Disko == p.Disko && s.Host == p.Host {
			fmt.Println("running")
			return nil
		}
		if stageNumber(s.Stage) >= stageNumber(install) {
			return fmt.Errorf("it is finishing the install of %s: wait for its reboot", s.Host)
		}
		if err := exec.Command("systemctl", "stop", unit).Run(); err != nil {
			return err
		}
	}
	if err := writeJSON(file("plan.json"), p); err != nil {
		return err
	}
	now := time.Now()
	next := State{Stage: disk, Host: p.Host, System: p.System, Disko: p.Disko, Formatted: s.Formatted, Started: now}
	if s.Host == p.Host && !s.Started.IsZero() {
		next.Started = s.Started
	}
	if err := writeState(next); err != nil {
		return err
	}
	_ = exec.Command("systemctl", "reset-failed", unit).Run()
	if err := exec.Command("systemctl", "start", "--no-block", unit).Run(); err != nil {
		return err
	}
	fmt.Println("started")
	return nil
}

type engine struct {
	Plan
	state State
	log   io.Writer
}

func (e *engine) say(format string, a ...any) { fmt.Fprintf(e.log, format+"\n", a...) }

func (e *engine) stage(name, title string) error {
	e.state.Stage = name
	e.say("==> [%d/%d] %s", stageNumber(name), len(stages), title)
	return writeState(e.state)
}

func run() error {
	p, err := readPlan()
	if err != nil {
		return err
	}
	f, err := os.OpenFile(file("log"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	defer f.Close()
	// The log is what `fleet` and the dashboard show; the journal has it too.
	e := &engine{Plan: p, state: readState(), log: io.MultiWriter(f, os.Stdout)}
	e.state.Failed, e.state.Error = false, ""
	for _, step := range []func() error{e.disks, e.fetch, e.copy, e.install, e.handover} {
		if err := step(); err != nil {
			e.say("    ! %v", err)
			if e.state.Stage == handover || e.state.Stage == reboot {
				// The way in over the tailnet, for whoever repairs this.
				_ = exec.Command("systemctl", "start", "--no-block", "tailscaled.service").Run()
			}
			e.state.Failed, e.state.Error = true, err.Error()
			_ = writeState(e.state)
			return err
		}
	}
	return nil
}

// command: a program whose output goes to the log, but for the lines quiet picks.
func (e *engine) command(quiet func(string) bool, name string, args ...string) error {
	c := exec.Command(name, args...)
	r, w, err := os.Pipe()
	if err != nil {
		return err
	}
	c.Stdout, c.Stderr = w, w
	if err := c.Start(); err != nil {
		w.Close()
		r.Close()
		return err
	}
	w.Close()
	done := make(chan struct{})
	go func() {
		defer close(done)
		b := bufio.NewReader(r)
		for {
			line, err := b.ReadString('\n')
			if line = strings.TrimRight(line, "\r\n"); line != "" && (quiet == nil || !quiet(line)) {
				e.say("%s", line)
			}
			if err != nil {
				return
			}
		}
	}()
	err = c.Wait()
	// What it left running may hold the pipe open: do not wait for that.
	select {
	case <-done:
	case <-time.After(2 * time.Second):
	}
	r.Close()
	if err != nil {
		return fmt.Errorf("%s: %w", filepath.Base(name), err)
	}
	return nil
}

func mounted(path string) bool {
	return exec.Command("mountpoint", "-q", path).Run() == nil
}

const formatNote = ".fleet-install" // on the new disk: which disk script made it, until it is installed

func (e *engine) disks() error {
	if err := e.stage(disk, "Preparing "+strings.Join(e.Disks, ", ")); err != nil {
		return err
	}
	note := filepath.Join(mnt, formatNote)
	ours := func() bool {
		b, err := os.ReadFile(note)
		return err == nil && string(b) == e.Host+" "+e.Disko+"\n"
	}
	if e.state.Formatted == e.Disko && mounted(mnt) && ours() {
		e.say("    ✓ partitioned already, by an earlier run")
	} else {
		reused := false
		if e.state.Formatted == "" && !mounted(mnt) {
			// The machine lost power halfway, perhaps: then its disk still says how far it was.
			var said []string
			err := e.command(func(l string) bool {
				if !strings.HasPrefix(l, "+") { // the script says each command it runs
					said = append(said, l)
				}
				return true
			}, e.Mount)
			reused = err == nil && ours()
			if err != nil && !e.mayErase() {
				for _, l := range said[max(0, len(said)-10):] {
					e.say("%s", l)
				}
			}
		}
		if reused {
			e.say("    ✓ taken up from an install that was interrupted: what was copied is still there")
			if err := e.repair(); err != nil {
				return err
			}
		} else if !e.mayErase() {
			_ = exec.Command("umount", "-R", mnt).Run()
			return errors.New("nothing was erased: the machine has started again since you confirmed that, or its disk could not be opened. Run fleet install again to confirm it anew")
		} else {
			_ = exec.Command("umount", "-R", mnt).Run()
			// The partitioning tools say a lot, which matters only when they fail.
			var said []string
			keep := func(l string) bool { said = append(said, l); return true }
			if err := e.command(keep, e.Disko); err != nil {
				for _, l := range said[max(0, len(said)-40):] {
					e.say("%s", l)
				}
				return fmt.Errorf("the disks could not be prepared: %w", err)
			}
			if !mounted(mnt) {
				return errors.New("the disk script ended, but nothing is mounted on " + mnt)
			}
			if err := os.WriteFile(note, []byte(e.Host+" "+e.Disko+"\n"), 0o600); err != nil {
				return err
			}
			// Before anything else goes there: if the power goes, this is how the disk is recognised.
			if err := exec.Command("sync", "-f", mnt).Run(); err != nil {
				return err
			}
			e.say("    ✓ partitioned")
		}
	}
	_ = os.Remove("/tmp/luks-passphrase") // it is in the disk's header now
	e.state.Formatted = e.Disko
	return writeState(e.state)
}

var modified = regexp.MustCompile(`path '(/nix/store/[^']+)' (?:was modified|disappeared, but)`)

// repair: Nix does not wait for the disk with each path (that would make every install many times
// slower), so if the power went, one may be registered whose files never got there whole. So
// here, and only here, all are read and checked, and the bad ones deleted: they are sent again.
func (e *engine) repair() error {
	nix := func(args ...string) ([]byte, error) {
		return exec.Command("nix-store", append([]string{"--store", mnt}, args...)...).CombinedOutput()
	}
	if !exists(filepath.Join(mnt, "nix/var/nix/db/db.sqlite")) {
		return nil
	}
	out, err := nix("--verify", "--check-contents")
	var bad []string
	for _, m := range modified.FindAllStringSubmatch(string(out), -1) {
		bad = append(bad, m[1])
	}
	if len(bad) == 0 && err == nil {
		return nil
	}
	if len(bad) > 0 {
		// With all that refer to them: Nix deletes nothing that is needed by what stays.
		all, qerr := exec.Command("nix-store", append([]string{"--store", mnt, "--query", "--referrers-closure"}, bad...)...).Output()
		if err = qerr; err == nil {
			_, err = nix(append([]string{"--delete", "--ignore-liveness"}, strings.Fields(string(all))...)...)
		}
	}
	if err == nil {
		e.say("    - %d paths were damaged when the power went: they are sent again", len(bad))
		return nil
	}
	e.say("    - the new system's store was damaged when the power went: all of it is sent again")
	for _, d := range []string{"nix/store", "nix/var/nix"} {
		// What is in it: the folder itself may be a file system of its own.
		in, _ := filepath.Glob(filepath.Join(mnt, d, "*"))
		for _, f := range in {
			if err := os.RemoveAll(f); err != nil {
				return err
			}
		}
	}
	return nil
}

// have: how much of the system is in the new disk's store.
func have(p Plan) (paths int, bytes, total int64) {
	for _, x := range p.Closure {
		total += x.Size
		if exists(filepath.Join(mnt, x.Path)) {
			paths++
			bytes += x.Size
		}
	}
	return paths, bytes, total
}

func (e *engine) progress() string {
	n, b, total := have(e.Plan)
	return fmt.Sprintf("%d of %d paths, %s of %s", n, len(e.Closure), size(b), size(total))
}

func (e *engine) missing(cached bool) []string {
	var out []string
	for _, x := range e.Closure {
		if (x.Cached || !cached) && !exists(filepath.Join(mnt, x.Path)) {
			out = append(out, x.Path)
		}
	}
	return out
}

func (e *engine) complete() bool {
	return exec.Command("nix", "path-info", "--store", mnt, e.System).Run() == nil
}

// fetch: the bulk of a system is in the binary caches, and the machine is often nearer to them
// than to whoever installs it. Nix checks their signatures. What it cannot get is no failure:
// that comes in the next stage.
func (e *engine) fetch() error {
	if err := e.stage(fetch, "Fetching what the binary caches have"); err != nil {
		return err
	}
	want := e.missing(true)
	if len(want) == 0 || e.complete() {
		e.say("    ✓ nothing left to fetch")
		return nil
	}
	stop := e.report()
	args := append([]string{"--store", mnt, "--realise", "--keep-going", "--max-jobs", "0"}, want...)
	last := ""
	err := e.command(func(l string) bool { last = l; return true }, "nix-store", args...)
	stop()
	if left := len(e.missing(true)); err != nil && left > 0 {
		e.say("    - %d paths could not be fetched (%s): they will be sent instead", left, strings.TrimSpace(last))
	}
	e.say("    ✓ %s", e.progress())
	return nil
}

// report: the progress, in the log, for as long as it changes.
func (e *engine) report() (stop func()) {
	quit := make(chan struct{})
	ended := make(chan struct{})
	go func() {
		defer close(ended)
		said := e.progress()
		for {
			select {
			case <-quit:
				return
			case <-time.After(10 * time.Second):
				if now := e.progress(); now != said {
					said = now
					e.say("    %s", now)
				}
			}
		}
	}()
	return func() { close(quit); <-ended }
}

// copy: whoever runs `fleet install` sends the rest. Nix registers a path only once all it refers
// to is there, so when the system itself is, everything is, whoever sent it and in however many
// attempts.
func (e *engine) copy() error {
	if err := e.stage(copying, "Receiving the rest from the computer that runs fleet"); err != nil {
		return err
	}
	stop := e.report()
	defer stop()
	for !e.complete() {
		time.Sleep(time.Second)
	}
	e.say("    ✓ all %d paths are here: from now on the machine finishes by itself", len(e.Closure))
	return nil
}

func (e *engine) install() error {
	if err := e.stage(install, "Installing "+e.Host); err != nil {
		return err
	}
	if extra := file("extra-" + e.Host); exists(extra) {
		// Its identity, and its /etc/nixos if it has one.
		if err := e.command(nil, "cp", "-rT", "--preserve=mode", extra, mnt); err != nil {
			return err
		}
		if err := os.Chmod(mnt, 0o755); err != nil {
			return err
		}
	}
	if err := os.MkdirAll(filepath.Join(mnt, "tmp"), 0o777); err != nil {
		return err
	}
	if err := os.Chmod(filepath.Join(mnt, "tmp"), 0o777|os.ModeSticky); err != nil {
		return err
	}
	return e.command(nil, "nixos-install", "--root", mnt, "--system", e.System, "--no-root-passwd", "--no-channel-copy")
}

// Installed: what the new system is told about its install (/var/lib/fleet-provision, deleted
// once `fleet` has verified it): how a later `fleet install` recognises that only that is left.
type Installed struct {
	Host   string `json:"host"`
	System string `json:"system"`
	Node   string `json:"node,omitempty"` // its Tailscale node id, which must stay the same
}

func (e *engine) handover() error {
	if err := e.stage(handover, "Handing over to the installed system"); err != nil {
		return err
	}
	done := Installed{Host: e.Host, System: e.System}
	if e.Tailscale {
		node, err := e.tailnet()
		if err != nil {
			return err
		}
		done.Node = node
	} else {
		_ = exec.Command("timeout", "15", "tailscale", "logout").Run()
	}
	if err := writeJSON(filepath.Join(mnt, "var/lib/fleet-provision/install.json"), done); err != nil {
		return err
	}
	if err := markInstalled(e.Host); err != nil {
		e.say("    ! the image could not leave its mark in /boot: %v", err)
	}
	if err := spendImage(e.Host); err != nil {
		e.say("    ! take the image out: it could not be set to start the disk from now on (%v)", err)
	}
	// UEFI: straight to the disk now, whatever is first in the boot order.
	if carried("image-id") != "" && exists("/sys/firmware/efi") {
		if err := startDisk(newBoot, filepath.Join(mnt, "boot")); err != nil {
			e.say("    ! the firmware could not be told to start the disk: %v", err)
		}
	}
	note := filepath.Join(mnt, formatNote)
	if err := os.Remove(note); err != nil {
		return err
	}
	if err := e.stage(reboot, "Restarting into "+e.Host); err != nil {
		return err
	}
	_ = exec.Command("sync").Run()
	if _, err := exec.LookPath("zpool"); err == nil {
		// A pool left imported here would have to be forced at the next boot.
		_ = exec.Command("umount", "-R", mnt).Run()
		_ = exec.Command("zpool", "export", "-a").Run()
	}
	if err := exec.Command("systemctl", "reboot").Run(); err != nil {
		// Still here: then this is still an install that can be taken up.
		_ = os.WriteFile(note, []byte(e.Host+" "+e.Disko+"\n"), 0o600)
		return fmt.Errorf("the machine is installed, but does not restart: %w", err)
	}
	return nil
}

// tailnet: the installed system takes over this very device. tailscaled is stopped first, so that
// its state is complete on disk and never in use twice. (This is where a connection over the
// tailnet ends: nothing after it needs one.) With the state goes the need for a key: left there,
// one could only make a second device. If it is not on the tailnet after a while, the state goes
// along all the same, for its machine key: then the key makes it this device, not another.
func (e *engine) tailnet() (node string, err error) {
	const state = "/var/lib/tailscale"
	if !exists(filepath.Join(state, "tailscaled.state")) {
		e.say("    - this machine has not been on the tailnet: the installed system joins with its key")
		return "", nil
	}
	t := tailnetStatus()
	for end := time.Now().Add(time.Minute); t.State != "Running" && time.Now().Before(end); t = tailnetStatus() {
		time.Sleep(2 * time.Second)
	}
	on := t.State == "Running" && t.ID != ""
	if on {
		e.say("    ✓ the same tailnet device: %s", strings.Join(t.IPs, ", "))
	} else {
		e.say("    - this machine is not on the tailnet (%s): the installed system joins with its key", or(t.State, "off"))
	}
	if err := exec.Command("systemctl", "stop", "tailscaled.service").Run(); err != nil {
		return "", err
	}
	to := filepath.Join(mnt, state)
	if err := os.MkdirAll(filepath.Dir(to), 0o755); err != nil {
		return "", err
	}
	if err := os.RemoveAll(to); err != nil {
		return "", err
	}
	if out, err := exec.Command("cp", "-a", state, to).CombinedOutput(); err != nil {
		return "", fmt.Errorf("the Tailscale state: %s", strings.TrimSpace(string(out)))
	}
	if !on {
		return "", nil
	}
	if err := os.RemoveAll(filepath.Join(mnt, "var/lib/fleet-tailscale")); err != nil {
		return "", err
	}
	return t.ID, nil
}

// follow: the log from offset on, as it grows. Whoever reads it counts the bytes, and so goes on
// where it was after a connection is lost.
func follow(out io.Writer, offset int64, host string) int {
	for {
		s := readState() // before the log: so what led to this state is printed
		if s.Host != "" && s.Host != host {
			fmt.Fprintf(out, "    ! this machine is %s now, not %s\n", s.Host, host)
			return followFailed
		}
		alive := active()
		if f, err := os.Open(file("log")); err == nil {
			if i, err := f.Stat(); err == nil && i.Size() < offset {
				offset = 0 // the machine started again since
			}
			if _, err := f.Seek(offset, io.SeekStart); err == nil {
				n, err := io.Copy(out, f)
				offset += n
				if err != nil {
					f.Close()
					return 255
				}
			}
			f.Close()
		}
		switch {
		case s.Failed:
			return followFailed
		case s.Stage == reboot:
			return followReboot
		case s.Stage == waiting || s.Stage == spent:
			return followIdle
		case s.Stage == copying && alive:
			return followCopy
		case !alive && time.Since(s.Updated) > 15*time.Second:
			fmt.Fprintln(out, "    ! the install stopped on the machine (journalctl -u fleet-install there)")
			return followFailed
		}
		time.Sleep(500 * time.Millisecond)
	}
}

func size(b int64) string {
	switch {
	case b >= 1e9:
		return fmt.Sprintf("%.1f GB", float64(b)/1e9)
	case b >= 1e6:
		return fmt.Sprintf("%.0f MB", float64(b)/1e6)
	}
	return fmt.Sprintf("%.0f kB", float64(b)/1e3)
}

func or(a, b string) string {
	if a != "" {
		return a
	}
	return b
}
