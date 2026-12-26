package main

// Review: before anything runs, what the journey will do with your answers. A journey that
// erases a disk asks you to type the machine's name first. A long review (setup: every answer
// and step) scrolls; what to type stays in view below it.

import (
	"fmt"
	"sort"
	"strings"

	"charm.land/bubbles/v2/textinput"
	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
	"github.com/charmbracelet/x/ansi"
)

type review struct {
	a       *app
	confirm textinput.Model
	wipe    string // what to type, if it erases a disk
	err     string
	top     int // the first line of the list in view
}

func newReview(a *app) *review {
	r := &review{a: a}
	if a.j.Confirm != "" {
		r.wipe = expand(a.j.Confirm, a.ans)
		t := textinput.New()
		t.Placeholder = r.wipe
		t.Prompt = "› "
		t.Focus()
		r.confirm = t
	}
	return r
}

func (r *review) Init() tea.Cmd { return nil }

func (r *review) Update(msg tea.Msg) tea.Cmd {
	a := r.a
	k, ok := msg.(tea.KeyPressMsg)
	if !ok {
		if r.wipe != "" {
			var cmd tea.Cmd
			r.confirm, cmd = r.confirm.Update(msg)
			return cmd
		}
		return nil
	}
	if r.scroll(k.String()) {
		return nil
	}
	switch k.String() {
	case "enter":
		if r.wipe != "" && strings.TrimSpace(r.confirm.Value()) != r.wipe {
			r.err = fmt.Sprintf("type %s to go on", r.wipe)
			return nil
		}
		return a.startRun()
	case "esc":
		if a.direct { // back to the questions: only ctrl+c leaves
			return a.ask(a.j.Questions)
		}
		return a.toHome()
	case "ctrl+e":
		return a.ask(a.j.Questions)
	case "ctrl+r":
		a.ws.SetDone(a.j, 0)
		return nil
	}
	if r.wipe != "" {
		var cmd tea.Cmd
		r.confirm, cmd = r.confirm.Update(msg)
		r.err = ""
		return cmd
	}
	switch k.String() {
	case "e", "c":
		return a.ask(a.j.Questions)
	case "r":
		a.ws.SetDone(a.j, 0)
	case "q":
		return a.toHome()
	}
	return nil
}

// scroll: moves the list for a scrolling key. Letters scroll only when no name is being typed.
func (r *review) scroll(key string) bool {
	list, _, h := r.layout()
	page := max(h-1, 1)
	letters := r.wipe == ""
	switch {
	case key == "up" || key == "k" && letters:
		r.top--
	case key == "down" || key == "j" && letters:
		r.top++
	case key == "pgup" || key == "b" && letters:
		r.top -= page
	case key == "pgdown" || key == "space" && letters || key == "f" && letters:
		r.top += page
	case key == "home" || key == "g" && letters:
		r.top = 0
	case key == "end" || key == "G" && letters:
		r.top = len(list)
	default:
		return false
	}
	r.top = max(min(r.top, len(list)-h), 0)
	return true
}

// layout: the list (answers and steps), what stays below it, and how many list lines fit.
func (r *review) layout() (list, pinned []string, h int) {
	a := r.a
	w := min(a.w-4, 110)
	list, pinned = r.list(w), r.pinned(w)
	// The header (2), the space around the panel (2), its border (2), the footer (1), and a
	// line for "more above / below".
	h = a.h - 7 - len(pinned) - 1
	if len(pinned) > 0 {
		h-- // a blank line before it
	}
	return list, pinned, max(h, 3)
}

func (r *review) list(w int) []string {
	a, s := r.a, r.a.s
	j := a.j
	var b []string
	b = append(b, s.Heading.Render(j.Name)+"  "+s.Muted.Render(j.Desc), "")

	// Answers
	if len(j.Questions) > 0 {
		b = append(b, s.Title.Render("Your answers"))
		keyW := 0
		for _, q := range j.Plain() {
			keyW = max(keyW, len(q.Name))
		}
		for _, q := range j.Plain() {
			v := strings.Join(strings.Fields(a.ans[q.Name]), " ")
			shown := s.Text.Render(v)
			if v == "" {
				shown = s.Faint.Render("(blank)")
			}
			b = append(b, "  "+s.Muted.Render(fmt.Sprintf("%-*s", keyW, q.Name))+"  "+shown)
		}
		names := make([]string, 0, len(a.known[j.Name]))
		for n := range a.known[j.Name] {
			names = append(names, n)
		}
		sort.Strings(names)
		for _, n := range names {
			b = append(b, "  "+s.Muted.Render(n)+"  "+s.Accent.Render("••••••••")+s.Faint.Render("  typed, never saved"))
		}
		b = append(b, "")
	}

	// Steps
	done := a.ws.Done(j)
	b = append(b, s.Title.Render("What it will do"))
	for i, st := range j.Steps {
		mark := s.Faint.Render(fmt.Sprintf("%2d", i+1))
		title := s.Text.Render(expand(st.Title, a.ans))
		if i < done {
			mark, title = s.Ok.Render(" ✓"), s.Muted.Render(expand(st.Title, a.ans)+"  (done)")
		}
		kind := ""
		switch st.Kind {
		case "sudo":
			kind = s.Warn.Render("  as root")
		case "tty":
			kind = s.Info.Render("  in your terminal")
		case "you":
			kind = s.Heading.Render("  you")
		case "note":
			kind = s.Faint.Render("  note")
		}
		b = append(b, " "+mark+"  "+title+kind)
		if st.Kind == "run" || st.Kind == "sudo" || st.Kind == "tty" {
			b = append(b, "     "+s.Faint.Render("$ "+st.Cmd))
		}
	}
	if done > 0 {
		b = append(b, "", s.Info.Render(fmt.Sprintf("Resumes at step %d: the steps before it are done.", done+1)))
	}
	// One line each, cut to the panel: the list's height is its number of lines.
	for i := range b {
		b[i] = ansi.Truncate(b[i], w-4, "…")
	}
	return b
}

// pinned: below the list, always in view: a disk is erased, so type the machine's name.
func (r *review) pinned(w int) []string {
	a, s := r.a, r.a.s
	if r.wipe == "" {
		return nil
	}
	warn := lipgloss.NewStyle().Border(lipgloss.ThickBorder(), false, false, false, true).
		BorderForeground(s.P.Err).PaddingLeft(1).Width(w - 4)
	what := []string{"This erases a disk.", "Everything on the disk of the machine reached as ", " is erased, and NixOS installed. Type its name to run:"}
	if !a.j.Wipe {
		what = []string{"This replaces a machine's system.", "The users, services and configuration of the machine reached as ", " are replaced (its disk is kept). Type its name to run:"}
	}
	box := []string{
		s.Err.Bold(true).Render(what[0]),
		s.Text.Render(what[1]) + s.Text.Bold(true).Render(r.wipe) + s.Text.Render(what[2]),
		r.confirm.View(),
	}
	if r.err != "" {
		box = append(box, s.Err.Render(r.err))
	}
	return strings.Split(warn.Render(strings.Join(box, "\n")), "\n")
}

func (r *review) View() string {
	a, s := r.a, r.a.s
	w := min(a.w-4, 110)
	list, pinned, h := r.layout()
	r.top = max(min(r.top, len(list)-h), 0)
	shown := list
	more := len(list) > h
	if more {
		shown = list[r.top : r.top+h]
	}
	b := append([]string{}, shown...)
	if more {
		var where []string
		if r.top > 0 {
			where = append(where, fmt.Sprintf("↑ %d more above", r.top))
		}
		if below := len(list) - r.top - h; below > 0 {
			where = append(where, fmt.Sprintf("↓ %d more below", below))
		}
		b = append(b, s.Faint.Render(strings.Join(where, "  ·  ")))
	}
	if len(pinned) > 0 {
		b = append(b, "")
		b = append(b, pinned...)
	}

	panel := s.PanelFocused.Width(w).Render(strings.Join(b, "\n"))
	keys := []string{"enter", "run", "ctrl+e", "change answers", "ctrl+r", "start over", "esc", "back"}
	if r.wipe == "" {
		keys = []string{"enter", "run", "e", "change answers", "r", "start over", "esc", "back"}
	}
	if more {
		keys = append([]string{"↑↓", "scroll"}, keys...)
	}
	return a.header(a.j.Name) + "\n" + lipgloss.NewStyle().Padding(1, 1).Render(panel) + "\n" + a.footer(keys...)
}
