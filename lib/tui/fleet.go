package main

// What the home screen shows of the fleet. site.json and the machines' folders are read at once; what Nix
// makes of each machine (facts) and which secrets are stored come in the background, as they
// take a moment (an evaluation, and sops).

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"

	tea "charm.land/bubbletea/v2"
)

type Fleet struct {
	Machines []string
	People   []Person
	Networks []string
	TimeZone string
	SetUp    bool   // setup has run: an admin may decrypt the secrets
	VCS      string // git, jj, or "" (none yet)
}

type Person struct {
	Name  string
	Admin bool
}

// Facts: one machine, as Nix evaluated it (legacyPackages.<system>.fleet.facts).
type Facts struct {
	Kind      string `json:"kind"` // managed, local, or legacy (hosts.json)
	Sealed    bool   `json:"sealed"`
	System    string `json:"system"`
	Ready     bool   `json:"ready"`
	Installed bool   `json:"installed"`
	Adopted   bool   `json:"adopted"`
	Encrypt   bool   `json:"encrypt"`
	Loader    string `json:"loader"`
	Deploy    string `json:"deployUser"`
	Tailscale bool   `json:"tailscale"`
	SSH       bool   `json:"ssh"`
	LAN       bool   `json:"lan"`
	Tailcat   bool   `json:"tailcat"`
	Fallback  bool   `json:"fallback"`
}

type SecretState struct {
	Name   string
	Stored bool
}

func loadFleet(root string) Fleet {
	var f Fleet
	var site struct {
		TimeZone string                          `json:"timeZone"`
		Users    map[string]struct{ Admin bool } `json:"users"`
		Wifi     map[string]json.RawMessage      `json:"wifi"`
		Secrets  struct{ Admins []string }       `json:"secrets"`
	}
	if b, err := os.ReadFile(filepath.Join(root, "site.json")); err == nil {
		json.Unmarshal(b, &site)
	}
	f.TimeZone = site.TimeZone
	f.SetUp = len(site.Secrets.Admins) > 0
	for n, u := range site.Users {
		f.People = append(f.People, Person{n, u.Admin})
	}
	slices.SortFunc(f.People, func(a, b Person) int {
		if a.Admin != b.Admin {
			if a.Admin {
				return -1
			}
			return 1
		}
		return strings.Compare(a.Name, b.Name)
	})
	for n := range site.Wifi {
		f.Networks = append(f.Networks, n)
	}
	slices.Sort(f.Networks)
	var hosts map[string]json.RawMessage
	if b, err := os.ReadFile(filepath.Join(root, "hosts.json")); err == nil {
		json.Unmarshal(b, &hosts)
	}
	for n := range hosts {
		f.Machines = append(f.Machines, n)
	}
	// A folder with a host.json in hosts/managed or hosts/local; in the first layout, a folder
	// with a default.nix is a machine by itself.
	add := func(dir, file string) {
		ds, err := os.ReadDir(filepath.Join(root, dir))
		if err != nil {
			return
		}
		for _, d := range ds {
			n := d.Name()
			if _, err := os.Stat(filepath.Join(root, dir, n, file)); err == nil && d.IsDir() && !slices.Contains(f.Machines, n) {
				f.Machines = append(f.Machines, n)
			}
		}
	}
	add("hosts/managed", "host.json")
	add("hosts/local", "host.json")
	add("hosts", "default.nix")
	slices.Sort(f.Machines)
	if fi, err := os.Stat(filepath.Join(root, ".jj")); err == nil && fi.IsDir() {
		f.VCS = "jj"
	} else if _, err := os.Stat(filepath.Join(root, ".git")); err == nil {
		f.VCS = "git"
	}
	return f
}

type factsMsg struct {
	facts map[string]Facts
	err   string
}

type secretsMsg []SecretState

// loadFacts evaluates what Nix makes of every machine.
func loadFacts(w *Workspace) tea.Cmd {
	return func() tea.Msg {
		cmd := `nix eval --json ".#legacyPackages.$(nix eval --impure --raw --expr builtins.currentSystem).fleet.facts"`
		c := w.Command(context.Background(), cmd, nil)
		var stderr strings.Builder
		c.Stderr = &stderr
		out, err := c.Output()
		if err != nil {
			lines := strings.Split(strings.TrimSpace(stderr.String()), "\n")
			msg := lines[len(lines)-1]
			for _, l := range lines {
				if strings.HasPrefix(strings.TrimSpace(l), "error:") {
					msg = strings.TrimSpace(l)
				}
			}
			return factsMsg{err: msg}
		}
		var facts map[string]Facts
		if err := json.Unmarshal(out, &facts); err != nil {
			return factsMsg{err: "the fleet's facts: " + err.Error()}
		}
		return factsMsg{facts: facts}
	}
}

// loadSecrets: the secrets the machines need, and whether each is stored (fleet-config).
func loadSecrets(w *Workspace) tea.Cmd {
	return func() tea.Msg {
		var s []SecretState
		for _, l := range w.List("fleet-config secrets 2>/dev/null", nil) {
			f := strings.Fields(l)
			if len(f) >= 2 {
				s = append(s, SecretState{f[0], f[1] == "[stored]"})
			}
		}
		return secretsMsg(s)
	}
}
