package main

// Plain mode: `fleet <journey> name=value ... --yes`, or without a terminal. The answers come
// from the command line and the workspace, every step's output goes straight to yours, and a
// secret is typed (or piped) where the step asks for it, as set-secret and fleet install do.

import (
	"bufio"
	"context"
	"fmt"
	"os"
	"strings"

	"charm.land/lipgloss/v2"
)

func runPlain(w *Workspace, j *Journey, answers map[string]string, yes bool) int {
	var missing []string
	for _, q := range j.Plain() {
		if _, ok := answers[q.Name]; !ok {
			missing = append(missing, q.Name)
		}
	}
	if len(missing) > 0 {
		fail("%s needs %s: give each as name=...", j.Name, strings.Join(missing, " "))
		return 1
	}
	if j.Confirm != "" && !yes {
		fail("%s changes %s for good: run it with --yes, or in a terminal", j.Name, expand(j.Confirm, answers))
		return 1
	}
	step := lipgloss.NewStyle().Foreground(lipgloss.Color("212")).Bold(true)
	faint := lipgloss.NewStyle().Faint(true)
	for i, s := range j.Steps {
		if i < w.Done(j) {
			continue
		}
		title := expand(s.Title, answers)
		lipgloss.Fprintln(os.Stderr, step.Render("▸ "+title))
		var err error
		switch s.Kind {
		case "note":
			lipgloss.Fprintln(os.Stderr, "  "+expand(s.Cmd, answers))
		case "you":
			text := expand(s.Cmd, answers)
			if yes {
				lipgloss.Fprintln(os.Stderr, faint.Render("  (you) "+text+" (--yes: going on)"))
			} else if !confirmTTY(text) {
				err = fmt.Errorf("stopped")
			}
		case "sudo":
			lipgloss.Fprintln(os.Stderr, faint.Render("  sudo "+short(s.Cmd)))
			c := w.Sudo(s.Cmd, answers)
			c.Stdin, c.Stdout, c.Stderr = os.Stdin, os.Stdout, os.Stderr
			err = c.Run()
		default:
			lipgloss.Fprintln(os.Stderr, faint.Render("  "+short(s.Cmd)))
			c := w.Command(context.Background(), s.Cmd, answers)
			c.Stdin, c.Stdout, c.Stderr = os.Stdin, os.Stdout, os.Stderr
			err = c.Run()
		}
		if err != nil {
			fail("step %d failed. Fix the cause, then run: fleet %s", i+1, j.Name)
			return 1
		}
		w.SetDone(j, i+1)
	}
	w.SetDone(j, 0)
	if j.Once {
		w.ForgetAnswers(j)
	}
	lipgloss.Fprintln(os.Stderr, step.Render("Done: "+j.Name))
	return 0
}

func confirmTTY(text string) bool {
	tty, err := os.OpenFile("/dev/tty", os.O_RDWR, 0)
	if err != nil {
		fail("this step needs you (%s): run it in a terminal, or with --yes", text)
		return false
	}
	defer tty.Close()
	fmt.Fprintf(tty, "  %s [y/N] ", text)
	line, _ := bufio.NewReader(tty).ReadString('\n')
	return strings.HasPrefix(strings.ToLower(strings.TrimSpace(line)), "y")
}

func fail(format string, a ...any) {
	red := lipgloss.NewStyle().Foreground(lipgloss.Color("203")).Bold(true)
	lipgloss.Fprintln(os.Stderr, red.Render("✗ ")+fmt.Sprintf(format, a...))
}

func short(s string) string {
	if r := []rune(s); len(r) > 100 {
		return string(r[:99]) + "…"
	}
	return s
}
