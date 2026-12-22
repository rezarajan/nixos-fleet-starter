package main

import (
	"bytes"
	"slices"
	"testing"
	"time"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/x/exp/teatest"
)

func key(t tea.KeyType) tea.KeyMsg { return tea.KeyMsg{Type: t} }

// shows waits until the screen shows every text: a key sent before the form has moved on is
// lost. It reads what was drawn since the last call.
func shows(t *testing.T, tm *teatest.TestModel, texts ...string) {
	t.Helper()
	teatest.WaitFor(t, tm.Output(), func(b []byte) bool {
		for _, text := range texts {
			if !bytes.Contains(b, []byte(text)) {
				return false
			}
		}
		return true
	}, teatest.WithDuration(5*time.Second))
}

// run plays keys into the form of qs, then returns the answers.
func run(t *testing.T, qs []question, list lister, keys func(*teatest.TestModel)) []string {
	t.Helper()
	m, answers := form(qs, list)
	tm := teatest.NewTestModel(t, m, teatest.WithInitialTermSize(100, 30))
	keys(tm)
	tm.WaitFinished(t, teatest.WithFinalTimeout(5*time.Second))
	return answers()
}

// A typo, Enter, then back to fix it before the next question is answered.
func TestBackToAnEarlierAnswer(t *testing.T) {
	qs := []question{
		{Name: "timezone", Question: "Time zone", How: "input"},
		{Name: "vcs", Question: "Version control", How: "choose", Options: []string{"git", "jj"}},
	}
	got := run(t, qs, nil, func(tm *teatest.TestModel) {
		shows(t, tm, "Time zone")
		tm.Type("Europe/Lodnon")
		tm.Send(key(tea.KeyEnter))
		shows(t, tm, "Version control")
		tm.Send(key(tea.KeyShiftTab)) // back to the time zone
		shows(t, tm, "Lodnon")
		for range "Lodnon" {
			tm.Send(key(tea.KeyBackspace))
		}
		tm.Type("London")
		tm.Send(key(tea.KeyEnter))
		shows(t, tm, "Version control")
		tm.Send(key(tea.KeyDown)) // jj
		tm.Send(key(tea.KeyEnter))
	})
	want := []string{"timezone=Europe/London", "vcs=jj"}
	if !slices.Equal(got, want) {
		t.Fatalf("got %q, want %q", got, want)
	}
}

// A list made from an earlier answer, and a "…" line that is typed.
func TestListsAndTypedLines(t *testing.T) {
	qs := []question{
		{Name: "target", Question: "What", How: "input", Value: "user admin"},
		{Name: "value", Question: "Value", How: "filter", Cmd: "values"},
	}
	list := func(cmd string, answers []string) []string {
		if cmd != "values" || !slices.Contains(answers, "target=user admin") {
			t.Errorf("list %q got %q", cmd, answers)
		}
		return []string{"remove old-key", "add…"}
	}
	got := run(t, qs, list, func(tm *teatest.TestModel) {
		shows(t, tm, "user admin")
		tm.Send(key(tea.KeyEnter))       // keep the current answer
		shows(t, tm, "Value", "old-key") // the question shows while searching
		tm.Send(key(tea.KeyDown))
		tm.Send(key(tea.KeyEnter)) // add…
		shows(t, tm, "Type the rest")
		tm.Type("ssh-ed25519 AAAA me")
		tm.Send(key(tea.KeyEnter))
	})
	want := []string{"target=user admin", "value=add ssh-ed25519 AAAA me"}
	if !slices.Equal(got, want) {
		t.Fatalf("got %q, want %q", got, want)
	}
}

// Changing answers later: a typed list answer comes back as its "…" line and the typed text.
func TestReopenTypedAnswer(t *testing.T) {
	qs := []question{{Name: "value", Question: "Value", How: "filter", Cmd: "values", Value: "add ssh-ed25519 AAAA me"}}
	list := func(string, []string) []string { return []string{"remove old-key", "add…"} }
	got := run(t, qs, list, func(tm *teatest.TestModel) {
		shows(t, tm, "> add…")
		tm.Send(key(tea.KeyEnter)) // add… is still chosen
		shows(t, tm, "AAAA me")
		tm.Type("2")
		tm.Send(key(tea.KeyEnter))
	})
	want := []string{"value=add ssh-ed25519 AAAA me2"}
	if !slices.Equal(got, want) {
		t.Fatalf("got %q, want %q", got, want)
	}
}

// Two lists, the second made from the first answer (fleet set: the target, then its settings).
func TestListFromAList(t *testing.T) {
	qs := []question{
		{Name: "target", Question: "What to change", How: "filter", Cmd: "targets"},
		{Name: "setting", Question: "Which setting", How: "filter", Cmd: "settings"},
	}
	list := func(cmd string, answers []string) []string {
		if cmd == "targets" {
			return []string{"fleet-wide", "machine pc"}
		}
		if slices.Contains(answers, "target=machine pc") {
			return []string{"disk.encrypt", "boot.loader"}
		}
		return []string{"timeZone", "keyboardLayout"}
	}
	got := run(t, qs, list, func(tm *teatest.TestModel) {
		shows(t, tm, "What to change", "fleet-wide")
		tm.Send(key(tea.KeyEnter))
		shows(t, tm, "Which setting", "keyboardLayout")
		tm.Send(key(tea.KeyShiftTab)) // back: another target
		shows(t, tm, "What to change")
		tm.Send(key(tea.KeyDown))
		tm.Send(key(tea.KeyEnter))
		shows(t, tm, "Which setting", "boot.loader") // its own settings now
		tm.Send(key(tea.KeyDown))
		tm.Send(key(tea.KeyEnter))
	})
	want := []string{"target=machine pc", "setting=boot.loader"}
	if !slices.Equal(got, want) {
		t.Fatalf("got %q, want %q", got, want)
	}
}

// Typing searches a list at once, on the first question and on one made from an answer.
func TestTypeToSearch(t *testing.T) {
	qs := []question{
		{Name: "target", Question: "What to change", How: "filter", Cmd: "targets"},
		{Name: "setting", Question: "Which setting", How: "filter", Cmd: "settings"},
	}
	list := func(cmd string, _ []string) []string {
		if cmd == "targets" {
			return []string{"fleet-wide", "machine pc", "user admin"}
		}
		return []string{"access.ssh.enable", "keyboardLayout", "timeZone"}
	}
	got := run(t, qs, list, func(tm *teatest.TestModel) {
		shows(t, tm, "What to change", "fleet-wide")
		tm.Type("user")
		shows(t, tm, "user")
		tm.Send(key(tea.KeyEnter))
		shows(t, tm, "Which setting", "access.ssh.enable")
		tm.Type("keyboard")
		shows(t, tm, "keyboard")
		tm.Send(key(tea.KeyEnter))
	})
	want := []string{"target=user admin", "setting=keyboardLayout"}
	if !slices.Equal(got, want) {
		t.Fatalf("got %q, want %q", got, want)
	}
}
