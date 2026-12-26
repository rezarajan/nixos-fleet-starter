package main

// What maintenance mode remembers of an install, in memory: /run/fleet-install.

import (
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"
)

var (
	runDir   = "/run/fleet-install"
	carryDir = "/var/lib/fleet-carry"
	mnt      = "/mnt"
)

// The stages of an install, in order. Before it: waiting. Instead of it: spent.
const (
	waiting  = "waiting"  // maintenance mode: no plan yet
	spent    = "spent"    // this image has installed this machine already
	disk     = "disk"     // partitioning, or taking up the disks an earlier run partitioned
	fetch    = "fetch"    // getting what the binary caches have, by itself
	copying  = "copy"     // the rest comes from the computer that runs fleet
	install  = "install"  // the system profile and the boot loader
	handover = "handover" // identity onto the disk
	reboot   = "reboot"
)

var stages = []string{disk, fetch, copying, install, handover, reboot}

func stageNumber(s string) int {
	for i, x := range stages {
		if x == s {
			return i + 1
		}
	}
	return 0
}

type State struct {
	Starting  bool      `json:"starting,omitempty"` // spent: the disk is started in a moment
	Stage     string    `json:"stage"`
	Failed    bool      `json:"failed"`
	Error     string    `json:"error,omitempty"`
	Host      string    `json:"host,omitempty"`
	System    string    `json:"system,omitempty"`
	Disko     string    `json:"disko,omitempty"`
	Formatted string    `json:"formatted,omitempty"` // the disk script /mnt was made with
	Started   time.Time `json:"started,omitzero"`
	Updated   time.Time `json:"updated,omitzero"`
}

// Plan: what `fleet install` hands over. Everything in it is a store path or a fact: the same
// configuration always gives the same plan, which is how a second run recognises the first.
type Plan struct {
	Host      string   `json:"host"`
	System    string   `json:"system"`
	Disko     string   `json:"disko"` // erases, partitions, mounts on /mnt
	Mount     string   `json:"mount"` // only mounts
	Disks     []string `json:"disks"`
	Tailscale bool     `json:"tailscale"` // the installed system is on the tailnet
	// Erase: the admin's word that the disks may be erased. It names the boot of this machine that it
	// was given in, and holds for no other: whatever makes the machine start again, nothing that was
	// installed since is erased by a word given before.
	Erase   string `json:"erase,omitempty"`
	Closure []Path `json:"closure"`
}

type Path struct {
	Path   string `json:"path"`
	Size   int64  `json:"size"`
	Cached bool   `json:"cached"` // signed by a binary cache: worth asking one for it
}

// bootID: this boot of the machine.
var bootID = func() string { return strings.TrimSpace(read("/proc/sys/kernel/random/boot_id")) }

func (p Plan) mayErase() bool { return p.Erase != "" && p.Erase == bootID() }

func file(name string) string { return filepath.Join(runDir, name) }

func readState() State {
	s := State{Stage: waiting}
	b, err := os.ReadFile(file("state.json"))
	if err == nil {
		_ = json.Unmarshal(b, &s)
	}
	return s
}

func writeState(s State) error {
	s.Updated = time.Now()
	return writeJSON(file("state.json"), s)
}

// writeJSON: whole or not at all, as others read these files while they change.
func writeJSON(path string, v any) error {
	b, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	tmp := path + ".new"
	if err := os.WriteFile(tmp, append(b, '\n'), 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func readPlan() (Plan, error) {
	var p Plan
	b, err := os.ReadFile(file("plan.json"))
	if err != nil {
		return p, err
	}
	return p, json.Unmarshal(b, &p)
}

// carried: a small file of the machine's identity, or "".
func carried(name string) string {
	b, err := os.ReadFile(filepath.Join(carryDir, name))
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

func exists(path string) bool {
	_, err := os.Lstat(path)
	return !errors.Is(err, fs.ErrNotExist)
}
