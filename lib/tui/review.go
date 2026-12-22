package main

// Review: before anything runs, what the journey will do with your answers. A journey that
// erases a disk asks you to type the machine's name first.

import (
	"fmt"
	"sort"
	"strings"

	"charm.land/bubbles/v2/textinput"
	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
)

type review struct {
	a       *app
	confirm textinput.Model
	wipe    string // what to type, if it erases a disk
	err     string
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
	switch k.String() {
	case "enter":
		if r.wipe != "" && strings.TrimSpace(r.confirm.Value()) != r.wipe {
			r.err = fmt.Sprintf("type %s to go on", r.wipe)
			return nil
		}
		return a.startRun()
	case "esc":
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

func (r *review) View() string {
	a, s := r.a, r.a.s
	j := a.j
	w := min(a.w-4, 110)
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
			b = append(b, "  "+s.Muted.Render(fmt.Sprintf("%-*s", keyW, q.Name))+"  "+truncate(shown, w-keyW-6))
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
			b = append(b, "     "+s.Faint.Render(truncate("$ "+st.Cmd, w-8)))
		}
	}
	if done > 0 {
		b = append(b, "", s.Info.Render(fmt.Sprintf("Resumes at step %d: the steps before it are done.", done+1)))
	}

	// A disk is erased: type the machine's name.
	if r.wipe != "" {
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
		b = append(b, "", warn.Render(strings.Join(box, "\n")))
	}

	panel := s.PanelFocused.Width(w).Render(strings.Join(b, "\n"))
	keys := []string{"enter", "run", "ctrl+e", "change answers", "ctrl+r", "start over", "esc", "back"}
	if r.wipe == "" {
		keys = []string{"enter", "run", "e", "change answers", "r", "start over", "esc", "back"}
	}
	return a.header(j.Name) + "\n" + lipgloss.NewStyle().Padding(1, 1).Render(panel) + "\n" + a.footer(keys...)
}
