package main

// The workspace: where a journey keeps its answers and its progress between runs (git
// ignores it), and how a step is run.
//
//   <fleet repo>/.fleet-guide/answers/<journey>   name=value, one per line (never secrets)
//   <fleet repo>/.fleet-guide/<journey>.<id>.done  how many steps are done
//
// Outside a fleet repo (the `new` journey) it is $XDG_STATE_HOME/fleet-guide.

import (
	"bufio"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

type Workspace struct {
	Root    string // the fleet repo (or where you are, outside one)
	Dir     string
	InFleet bool
	Path    string // FLEET_GUIDE_PATH: the only programs steps see
	secrets string // a private directory for the secrets of this run (FLEET_SECRETS)
}

func openWorkspace() (*Workspace, error) {
	wd, err := os.Getwd()
	if err != nil {
		return nil, err
	}
	w := &Workspace{Root: wd, Path: os.Getenv("FLEET_GUIDE_PATH")}
	for d := wd; ; d = filepath.Dir(d) {
		if _, err := os.Stat(filepath.Join(d, "site.json")); err == nil {
			w.Root, w.InFleet = d, true
			break
		}
		if d == filepath.Dir(d) {
			break
		}
	}
	if w.InFleet {
		w.Dir = filepath.Join(w.Root, ".fleet-guide")
	} else {
		state := os.Getenv("XDG_STATE_HOME")
		if state == "" {
			state = filepath.Join(os.Getenv("HOME"), ".local", "state")
		}
		w.Dir = filepath.Join(state, "fleet-guide")
	}
	if err := os.MkdirAll(filepath.Join(w.Dir, "answers"), 0o755); err != nil {
		return nil, err
	}
	if err := os.WriteFile(filepath.Join(w.Dir, ".gitignore"), []byte("*\n"), 0o644); err != nil {
		return nil, err
	}
	w.migrate()
	return w, nil
}

// Answers were once one file for every journey: setup's keys are what the others used from it.
func (w *Workspace) migrate() {
	old := filepath.Join(w.Dir, "answers.old")
	if fi, err := os.Stat(filepath.Join(w.Dir, "answers")); err == nil && !fi.IsDir() {
		os.Rename(filepath.Join(w.Dir, "answers"), old)
		os.MkdirAll(filepath.Join(w.Dir, "answers"), 0o755)
		a := readAnswers(old)
		keep := map[string]string{}
		for _, k := range []string{"key", "sshkey"} {
			if v, ok := a[k]; ok {
				keep[k] = v
			}
		}
		writeAnswers(filepath.Join(w.Dir, "answers", "setup"), keep)
	}
}

func (w *Workspace) answersFile(j *Journey) string { return filepath.Join(w.Dir, "answers", j.Name) }

func (w *Workspace) Answers(j *Journey) map[string]string { return readAnswers(w.answersFile(j)) }

func (w *Workspace) SaveAnswers(j *Journey, a map[string]string) error {
	return writeAnswers(w.answersFile(j), a)
}

func (w *Workspace) ForgetAnswers(j *Journey) { os.Remove(w.answersFile(j)) }

func readAnswers(path string) map[string]string {
	a := map[string]string{}
	f, err := os.Open(path)
	if err != nil {
		return a
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		if k, v, ok := strings.Cut(sc.Text(), "="); ok && k != "" {
			a[k] = v
		}
	}
	return a
}

func writeAnswers(path string, a map[string]string) error {
	keys := make([]string, 0, len(a))
	for k := range a {
		keys = append(keys, k)
	}
	slices.Sort(keys)
	var b strings.Builder
	for _, k := range keys {
		fmt.Fprintf(&b, "%s=%s\n", k, strings.ReplaceAll(a[k], "\n", " "))
	}
	tmp := path + ".new"
	if err := os.WriteFile(tmp, []byte(b.String()), 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func (w *Workspace) progressFile(j *Journey) string {
	return filepath.Join(w.Dir, j.Name+"."+j.ID()+".done")
}

// Done: how many of the journey's steps are done.
func (w *Workspace) Done(j *Journey) int {
	b, err := os.ReadFile(w.progressFile(j))
	if err != nil {
		return 0
	}
	n, _ := strconv.Atoi(strings.TrimSpace(string(b)))
	return n
}

func (w *Workspace) SetDone(j *Journey, n int) {
	if n == 0 {
		os.Remove(w.progressFile(j))
		return
	}
	os.WriteFile(w.progressFile(j), []byte(strconv.Itoa(n)+"\n"), 0o644)
}

// SetupKey: your age key, from setup's answers.
func (w *Workspace) SetupKey() string {
	return readAnswers(filepath.Join(w.Dir, "answers", "setup"))["key"]
}

// PutSecrets writes this run's secrets, one file each, in a private directory on tmpfs that
// Close deletes. Steps find it as $FLEET_SECRETS (set-secret, fleet install read it).
func (w *Workspace) PutSecrets(s map[string]string) error {
	if len(s) == 0 {
		return nil
	}
	if w.secrets == "" {
		base := os.Getenv("XDG_RUNTIME_DIR")
		if base == "" {
			base = os.TempDir()
		}
		d, err := os.MkdirTemp(base, "fleet-secrets.")
		if err != nil {
			return err
		}
		w.secrets = d
	}
	for k, v := range s {
		if strings.ContainsAny(k, "/\x00") || k == "" || k == "." || k == ".." {
			return fmt.Errorf("not a secret name: %q", k)
		}
		if err := os.WriteFile(filepath.Join(w.secrets, k), []byte(v), 0o600); err != nil {
			return err
		}
	}
	return nil
}

func (w *Workspace) Close() {
	if w.secrets != "" {
		os.RemoveAll(w.secrets)
		w.secrets = ""
	}
}

// Env: the clean environment a step runs in. What the tools need to find your configuration
// (Nix, git, jj, ssh, gpg, sops), the answers as variables, and nothing else.
func (w *Workspace) Env(answers map[string]string) []string {
	e := []string{
		"PATH=" + w.Path,
		"HOME=" + os.Getenv("HOME"),
		"TERM=" + or(os.Getenv("TERM"), "xterm-256color"),
		"LANG=" + or(os.Getenv("LANG"), "C.UTF-8"),
		"FLEET_WS=" + w.Dir,
	}
	nc := "extra-experimental-features = nix-command flakes"
	if v := os.Getenv("NIX_CONFIG"); v != "" {
		nc = v + "\n" + nc
	}
	e = append(e, "NIX_CONFIG="+nc)
	for _, kv := range os.Environ() {
		k, _, _ := strings.Cut(kv, "=")
		switch {
		case k == "USER", k == "LOGNAME", k == "TMPDIR", k == "SSH_AUTH_SOCK", k == "GNUPGHOME", k == "GPG_TTY",
			strings.HasPrefix(k, "XDG_"), strings.HasPrefix(k, "SOPS_"),
			strings.HasPrefix(k, "FLEET_") && k != "FLEET_SECRETS" && k != "FLEET_WS":
			e = append(e, kv)
		}
	}
	if os.Getenv("SOPS_AGE_KEY_FILE") == "" {
		if k := w.SetupKey(); k != "" {
			e = append(e, "SOPS_AGE_KEY_FILE="+k)
		}
	}
	if w.secrets != "" {
		e = append(e, "FLEET_SECRETS="+w.secrets)
	} else if v := os.Getenv("FLEET_SECRETS"); v != "" {
		e = append(e, "FLEET_SECRETS="+v)
	}
	keys := make([]string, 0, len(answers))
	for k := range answers {
		keys = append(keys, k)
	}
	slices.Sort(keys)
	for _, k := range keys {
		if validVar(k) {
			e = append(e, k+"="+answers[k])
		}
	}
	return e
}

func validVar(k string) bool {
	if k == "" || (k[0] >= '0' && k[0] <= '9') {
		return false
	}
	for _, c := range k {
		if !(c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9') {
			return false
		}
	}
	return true
}

func or(a, b string) string {
	if a != "" {
		return a
	}
	return b
}

// Command: a step's shell line, run by bash from the guide's programs, in the fleet repo.
func (w *Workspace) Command(ctx context.Context, line string, answers map[string]string) *exec.Cmd {
	bash := lookIn(w.Path, "bash")
	c := exec.CommandContext(ctx, bash, "-c", line)
	c.Dir = w.Root
	c.Env = w.Env(answers)
	return c
}

// Sudo: a step as root (`sudo ...`): the system's sudo, then the same clean environment.
func (w *Workspace) Sudo(line string, answers map[string]string) *exec.Cmd {
	sudo := "sudo"
	for _, s := range []string{"/run/wrappers/bin/sudo", "/usr/bin/sudo"} {
		if fi, err := os.Stat(s); err == nil && !fi.IsDir() {
			sudo = s
			break
		}
	}
	args := append([]string{"env", "-i"}, w.Env(answers)...)
	args = append(args, lookIn(w.Path, "bash"), "-c", line)
	c := exec.Command(sudo, args...)
	c.Dir = w.Root
	return c
}

// List: the lines a command prints (a list question's choices).
func (w *Workspace) List(cmd string, answers map[string]string) []string {
	out, _ := w.Command(context.Background(), cmd, answers).Output()
	var lines []string
	for _, l := range strings.Split(string(out), "\n") {
		if l = strings.TrimSpace(l); l != "" {
			lines = append(lines, l)
		}
	}
	return lines
}

func lookIn(path, name string) string {
	for _, d := range filepath.SplitList(path) {
		p := filepath.Join(d, name)
		if fi, err := os.Stat(p); err == nil && !fi.IsDir() && fi.Mode()&0o111 != 0 {
			return p
		}
	}
	if p, err := exec.LookPath(name); err == nil {
		return p
	}
	return name
}
