package main

import (
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	tea "charm.land/bubbletea/v2"
)

// The journeys the app ships with: each parses into something it can run.
func TestShippedJourneys(t *testing.T) {
	path := os.Getenv("FLEET_GUIDE_JOURNEYS") // the Nix build passes it: its source is lib/tui
	if path == "" {
		path = "../../scripts/journeys.txt"
	}
	js, err := parseJourneys(path)
	if err != nil {
		t.Fatal(err)
	}
	byName := map[string]*Journey{}
	for _, j := range js {
		byName[j.Name] = j
		if j.Desc == "" || j.Section == "" || len(j.Steps) == 0 {
			t.Errorf("%s: needs a description, a section and steps", j.Name)
		}
		for _, q := range j.Questions {
			if q.Text == "" || !slices.Contains([]string{"input", "choose", "filter", "secret", "password"}, q.How) {
				t.Errorf("%s: question %s: text %q, how %q", j.Name, q.Name, q.Text, q.How)
			}
			if !q.Secret() && !validVar(q.Name) {
				t.Errorf("%s: %s is not a variable name", j.Name, q.Name)
			}
		}
		for _, s := range j.Steps {
			if !slices.Contains([]string{"run", "sudo", "tty", "note", "you"}, s.Kind) || s.Title == "" || s.Cmd == "" {
				t.Errorf("%s: step %+v", j.Name, s)
			}
		}
	}
	// What erases a disk asks you to type the machine's name; adopt, to confirm.
	for _, n := range []string{"install", "usb", "reach"} {
		if j := byName[n]; j == nil || !j.Wipe {
			t.Errorf("%s: should be marked ! wipe", n)
		}
	}
	if j := byName["adopt"]; j == nil || j.Confirm == "" {
		t.Error("adopt: should be marked ! confirm")
	}
	// An encrypted machine's install asks for its disk passphrase.
	if q, ok := byName["install"].Question("disk-passphrase"); !ok || q.How != "password" {
		t.Error("install: no disk-passphrase question")
	}
}

func TestParse(t *testing.T) {
	p := filepath.Join(t.TempDir(), "j.txt")
	os.WriteFile(p, []byte(`### Machines
## add | Add a machine
? host | Name of the machine
? kind | Kind | choose a b
? pw-* | Password for * | password each echo "$host"
! wipe $host
Make it | fleet-config add "$host"
Tell them | note: Next: install $host
Plug it in | you: Plug in the stick
Log in | tty: fleet connect "$host"
`), 0o644)
	js, err := parseJourneys(p)
	if err != nil || len(js) != 1 {
		t.Fatal(js, err)
	}
	j := js[0]
	if j.Name != "add" || j.Desc != "Add a machine" || j.Section != "Machines" || !j.Wipe {
		t.Errorf("journey %+v", j)
	}
	if len(j.Questions) != 3 || j.Questions[1].How != "choose" || !slices.Equal(j.Questions[1].Options, []string{"a", "b"}) ||
		j.Questions[2].How != "password" || j.Questions[2].Cmd != `echo "$host"` {
		t.Errorf("questions %+v", j.Questions)
	}
	kinds := []string{}
	for _, s := range j.Steps {
		kinds = append(kinds, s.Kind)
	}
	if !slices.Equal(kinds, []string{"run", "note", "you", "tty"}) {
		t.Errorf("steps %+v", j.Steps)
	}
	if len(j.Plain()) != 2 {
		t.Errorf("plain questions %+v", j.Plain())
	}
	if got := expand("Next: install $host, ${host}", map[string]string{"host": "web-01"}); got != "Next: install web-01, web-01" {
		t.Errorf("expand: %q", got)
	}
}

func TestWorkspace(t *testing.T) {
	root := t.TempDir()
	os.WriteFile(filepath.Join(root, "site.json"), []byte("{}"), 0o644)
	os.MkdirAll(filepath.Join(root, "hosts", "web"), 0o755)
	t.Chdir(filepath.Join(root, "hosts", "web"))
	t.Setenv("XDG_RUNTIME_DIR", t.TempDir())
	w, err := openWorkspace()
	if err != nil {
		t.Fatal(err)
	}
	if w.Root != root || !w.InFleet || w.Dir != filepath.Join(root, ".fleet-guide") {
		t.Fatalf("workspace %+v", w)
	}
	j := journey("set", "x")
	a := map[string]string{"value": "set a=b c", "target": "machine web"}
	if err := w.SaveAnswers(j, a); err != nil {
		t.Fatal(err)
	}
	if got := w.Answers(j); !reflect.DeepEqual(got, a) {
		t.Errorf("answers %v", got)
	}
	w.SetDone(j, 2)
	if w.Done(j) != 2 || journey("set", "y").ID() == j.ID() {
		t.Error("progress belongs to this version of the journey")
	}
	// Secrets: private files, gone at the end.
	if err := w.PutSecrets(map[string]string{"wifi-main": "hunter2"}); err != nil {
		t.Fatal(err)
	}
	env := w.Env(a)
	var dir string
	for _, e := range env {
		if v, ok := strings.CutPrefix(e, "FLEET_SECRETS="); ok {
			dir = v
		}
	}
	fi, err := os.Stat(filepath.Join(dir, "wifi-main"))
	if err != nil || fi.Mode().Perm() != 0o600 {
		t.Fatalf("secret file %v %v", fi, err)
	}
	if !slices.Contains(env, "value=set a=b c") {
		t.Error("answers are not in the environment")
	}
	if w.PutSecrets(map[string]string{"../x": "y"}) == nil {
		t.Error("a secret name with a slash")
	}
	w.Close()
	if _, err := os.Stat(dir); !os.IsNotExist(err) {
		t.Error("secrets left behind")
	}
}

func journey(name, body string) *Journey {
	j := &Journey{Name: name}
	j.body.WriteString(body)
	return j
}

// drive: hand the form a message, then what its commands return, as the program would.
// Timers (cursor blinks) are left out: a command that does not return at once is dropped.
func drive(f *askForm, msgs ...tea.Msg) {
	queue := msgs
	for n := 0; len(queue) > 0 && n < 2000; n++ {
		m := queue[0]
		queue = queue[1:]
		if m == nil {
			continue
		}
		if rv := reflect.ValueOf(m); rv.Kind() == reflect.Slice { // a batch or a sequence
			for i := 0; i < rv.Len(); i++ {
				if c, ok := rv.Index(i).Interface().(tea.Cmd); ok {
					queue = append(queue, call(c))
				}
			}
			continue
		}
		queue = append(queue, call(f.Update(m)))
	}
}

func call(c tea.Cmd) tea.Msg {
	if c == nil {
		return nil
	}
	got := make(chan tea.Msg, 1)
	go func() { got <- c() }()
	select {
	case m := <-got:
		return m
	case <-time.After(30 * time.Millisecond):
		return nil
	}
}

func typeIn(s string) []tea.Msg {
	var m []tea.Msg
	for _, r := range s {
		m = append(m, tea.KeyPressMsg{Code: r, Text: string(r)})
	}
	return m
}

var (
	enter = tea.KeyPressMsg{Code: tea.KeyEnter}
	back  = tea.KeyPressMsg{Code: tea.KeyTab, Mod: tea.ModShift}
)

// A password for each person: a typo is caught, and shift+tab goes back to fix the one before.
func TestFormSecrets(t *testing.T) {
	qs := []Question{
		{Name: "people", Text: "People"},
		{Name: "password-hash-*", Text: "Password for *", How: "password", Cmd: `for u in $people; do echo "$u"; done`},
	}
	list := func(cmd string, a map[string]string) []string { return strings.Fields(a["people"]) }
	f := newAskForm(qs, map[string]string{}, map[string]string{}, list, newStyles(true), true, 80)
	drive(f, f.Init())
	drive(f, typeIn("alice bob")...)
	drive(f, enter)
	drive(f, typeIn("pw-alice")...)
	drive(f, enter)
	drive(f, typeIn("pw-alicf")...) // a typo
	drive(f, enter)
	if !strings.Contains(f.View(), "differ") {
		t.Fatalf("a typo goes on:\n%s", f.View())
	}
	// Back to the first entry: fix both.
	drive(f, back)
	drive(f, slices.Repeat([]tea.Msg{tea.KeyPressMsg{Code: tea.KeyBackspace}}, 8)...)
	drive(f, typeIn("pw-alice2")...)
	drive(f, enter)
	drive(f, slices.Repeat([]tea.Msg{tea.KeyPressMsg{Code: tea.KeyBackspace}}, 8)...)
	drive(f, typeIn("pw-alice2")...)
	drive(f, enter)
	drive(f, typeIn("pw-bob")...)
	drive(f, enter)
	drive(f, typeIn("pw-bob")...)
	drive(f, enter)
	if !f.Done() {
		t.Fatalf("not done:\n%s", f.View())
	}
	plain, sec := f.results()
	if plain["people"] != "alice bob" ||
		!reflect.DeepEqual(sec, map[string]string{"password-hash-alice": "pw-alice2", "password-hash-bob": "pw-bob"}) {
		t.Errorf("results %v %v", plain, sec)
	}
}

// A long review (setup) fits the terminal and scrolls to its last step; for a journey that
// erases a disk, what to type stays in view, and letters typed there do not scroll.
func TestReviewScrolls(t *testing.T) {
	path := os.Getenv("FLEET_GUIDE_JOURNEYS")
	if path == "" {
		path = "../../scripts/journeys.txt"
	}
	js, err := parseJourneys(path)
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	a := newApp(&Workspace{Root: dir, Dir: dir}, js)
	a.w, a.h = 100, 24
	key := func(k string) tea.KeyPressMsg {
		switch k {
		case "end":
			return tea.KeyPressMsg{Code: tea.KeyEnd}
		case "home":
			return tea.KeyPressMsg{Code: tea.KeyHome}
		}
		return tea.KeyPressMsg{Code: rune(k[0]), Text: k}
	}
	open := func(name string) {
		a.j, a.ans = a.journey(name), map[string]string{"host": "pc"}
		a.screen, a.review = reviewScreen, newReview(a)
	}

	open("setup")
	v := a.review.View()
	last := expand(a.j.Steps[len(a.j.Steps)-1].Title, a.ans)
	if h := strings.Count(v, "\n") + 1; h > a.h {
		t.Fatalf("setup's review is %d lines in a %d-line terminal:\n%s", h, a.h, v)
	}
	if strings.Contains(v, last) || !strings.Contains(v, "more below") {
		t.Fatalf("setup's review should scroll, its last step below:\n%s", v)
	}
	a.review.Update(key("end"))
	if v = a.review.View(); !strings.Contains(v, last) || !strings.Contains(v, "more above") {
		t.Fatalf("end does not show the last step:\n%s", v)
	}
	a.review.Update(key("home"))
	if v = a.review.View(); !strings.Contains(v, "Your answers") {
		t.Fatalf("home does not go back to the top:\n%s", v)
	}

	a.h = 20
	open("install")
	a.review.Update(key("j"))
	v = a.review.View()
	if h := strings.Count(v, "\n") + 1; h > a.h || !strings.Contains(v, "name to run") {
		t.Fatalf("install's review: %d lines, or no place to type the name:\n%s", h, v)
	}
	if a.review.top != 0 || a.review.confirm.Value() != "j" {
		t.Errorf("j typed into the name scrolled (top %d) or was lost (%q)", a.review.top, a.review.confirm.Value())
	}
}

func TestTypedLines(t *testing.T) {
	for _, c := range []struct{ prefix, typed, want string }{
		{"set ", "true", "set  true"}, // the line's own trailing space stays
		{"set", "true", "set true"},
		{"/home/me/", "k.txt", "/home/me/k.txt"},
		{"/", "mnt/k.txt", "/mnt/k.txt"},
		{"", "/mnt/k.txt", "/mnt/k.txt"},
	} {
		if got := joinTyped(c.prefix, c.typed); got != c.want {
			t.Errorf("joinTyped(%q, %q) = %q, want %q", c.prefix, c.typed, got, c.want)
		}
	}
	lines := []string{"/a/keys.txt", "/home/me/…", "/…"}
	for a, want := range map[string][2]string{
		"/a/keys.txt":    {"/a/keys.txt", ""},
		"/home/me/k.txt": {"/home/me/…", "k.txt"},
		"/mnt/k.txt":     {"/…", "mnt/k.txt"},
	} {
		if l, ty := pick(lines, a); l != want[0] || ty != want[1] {
			t.Errorf("pick(%q) = %q, %q; want %q, %q", a, l, ty, want[0], want[1])
		}
	}
}
