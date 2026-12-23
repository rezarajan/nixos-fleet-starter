package main

// Home: what you can do (the journeys, searchable), what your fleet is, and what to do next.
// Tab moves to the machines, where a key starts a journey for the machine you are on.

import (
	"fmt"
	"slices"
	"strings"

	"charm.land/bubbles/v2/textinput"
	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
)

type home struct {
	a        *app
	search   textinput.Model
	sel      int // in the filtered journeys
	machines bool
	msel     int
	moved    bool // you chose a journey: stop following the suggested next one
}

// A machine's actions on home: key, journey, the answer it fills in.
var machineActions = []struct{ key, journey, what string }{
	{"i", "install", "install"},
	{"c", "connect", "connect"},
	{"d", "deploy", "deploy"},
	{"s", "set", "settings"},
	{"x", "remove", "remove"},
}

func newHome(a *app) *home {
	t := textinput.New()
	t.Placeholder = "type to search what to do"
	t.Prompt = "  "
	t.Focus()
	return &home{a: a, search: t}
}

// shown: the journeys, in their sections; while searching, those that match, best first.
func (h *home) shown() []*Journey {
	q := strings.ToLower(strings.TrimSpace(h.search.Value()))
	if q == "" {
		return h.a.journeys
	}
	type hit struct {
		j     *Journey
		score int
	}
	var hits []hit
	for _, j := range h.a.journeys {
		if sc := match(j, q); sc > 0 {
			hits = append(hits, hit{j, sc})
		}
	}
	slices.SortStableFunc(hits, func(a, b hit) int { return b.score - a.score })
	js := make([]*Journey, len(hits))
	for i, x := range hits {
		js[i] = x.j
	}
	return js
}

// match: how well a journey matches what you typed (0: not at all). Its name first, then the
// words of what it does.
func match(j *Journey, q string) int {
	name := strings.ToLower(j.Name)
	switch {
	case name == q:
		return 100
	case strings.HasPrefix(name, q):
		return 80
	case strings.Contains(name, q):
		return 60
	}
	score := 0
	words := strings.FieldsFunc(strings.ToLower(j.Desc+" "+j.Section), func(r rune) bool {
		return !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-')
	})
	for _, w := range strings.Fields(q) {
		best := 0
		for _, d := range words {
			switch {
			case d == w:
				best = max(best, 40)
			case strings.HasPrefix(d, w):
				best = max(best, 30)
			}
		}
		if best == 0 {
			return 0
		}
		score += best
	}
	return min(score, 59)
}

// next: the journey that comes next for this fleet, and why.
func (h *home) next() (string, map[string]string, string) {
	a := h.a
	switch {
	case !a.ws.InFleet:
		return "new", nil, "you are not in a fleet repo: make one"
	case a.fleet.VCS == "":
		return "init", nil, "Nix only sees files version control knows"
	case !a.fleet.SetUp:
		return "setup", nil, "your keys, time zone and people are not set up yet"
	case len(a.fleet.Machines) == 0:
		return "add", nil, "the fleet has no machines yet"
	}
	for _, sec := range a.secrets {
		if !sec.Stored {
			return "secret", map[string]string{}, sec.Name + " is not stored yet"
		}
	}
	for _, m := range a.fleet.Machines {
		if f, ok := a.facts[m]; ok && !f.Ready {
			return "install", map[string]string{"host": m}, m + " is not installed yet"
		}
	}
	return "deploy", nil, "everything is set up: deploy your changes"
}

func (h *home) Update(msg tea.Msg) tea.Cmd {
	a := h.a
	k, ok := msg.(tea.KeyPressMsg)
	if !ok {
		var cmd tea.Cmd
		h.search, cmd = h.search.Update(msg)
		return cmd
	}
	shown := h.shown()
	switch k.String() {
	case "tab", "shift+tab":
		if len(a.fleet.Machines) > 0 {
			h.machines = !h.machines
		}
		return nil
	case "ctrl+n":
		name, sets, _ := h.next()
		if j := a.journey(name); j != nil {
			return a.start(j, sets)
		}
		return nil
	}
	if h.machines {
		switch k.String() {
		case "up", "k":
			h.msel = max(h.msel-1, 0)
		case "down", "j":
			h.msel = min(h.msel+1, len(a.fleet.Machines)-1)
		case "esc":
			h.machines = false
		case "q":
			return tea.Quit
		default:
			for _, act := range machineActions {
				if k.String() == act.key {
					m := a.fleet.Machines[h.msel]
					sets := map[string]string{"host": m}
					switch act.journey {
					case "set":
						sets = map[string]string{"target": "machine " + m}
					case "deploy":
						sets = map[string]string{"on": m}
					}
					if j := a.journey(act.journey); j != nil {
						return a.start(j, sets)
					}
				}
			}
		}
		return nil
	}
	switch k.String() {
	case "up", "ctrl+p":
		h.follow()
		h.sel, h.moved = max(h.sel-1, 0), true
		return nil
	case "down", "ctrl+j":
		h.follow()
		h.sel, h.moved = min(h.sel+1, len(shown)-1), true
		return nil
	case "enter":
		h.follow()
		if h.sel < len(shown) {
			return a.start(shown[h.sel], nil)
		}
		return nil
	case "esc":
		if h.search.Value() == "" {
			return tea.Quit
		}
		h.search.SetValue("")
		h.sel = 0
		return nil
	}
	var cmd tea.Cmd
	before := h.search.Value()
	h.search, cmd = h.search.Update(msg)
	if h.search.Value() != before {
		h.sel, h.moved = 0, h.search.Value() != ""
	}
	return cmd
}

// follow: until you move, the suggested next journey is the one chosen.
func (h *home) follow() {
	if h.moved || h.search.Value() != "" {
		return
	}
	name, _, _ := h.next()
	for i, j := range h.shown() {
		if j.Name == name {
			h.sel = i
		}
	}
}

// chosen: the journey the menu is on.
func (h *home) chosen() *Journey {
	h.follow()
	if js := h.shown(); h.sel < len(js) {
		return js[h.sel]
	}
	return nil
}

func (h *home) View() string {
	a := h.a
	bodyH := max(a.h-4, 8)
	wide := a.w >= 100
	menuW := a.w - 2
	if wide {
		menuW = min(max(a.w*2/5, 46), 60)
	}
	menu := h.menuView(menuW, bodyH)
	var body string
	if wide {
		dash := h.dashView(a.w-menuW-3, bodyH)
		body = lipgloss.JoinHorizontal(lipgloss.Top, menu, " ", dash)
	} else {
		body = menu
	}
	keys := []string{"↑↓", "choose", "enter", "start", "ctrl+n", "next step"}
	if len(a.fleet.Machines) > 0 {
		keys = append(keys, "tab", "machines")
	}
	if h.machines {
		keys = []string{"↑↓", "machine"}
		for _, act := range machineActions {
			keys = append(keys, act.key, act.what)
		}
		keys = append(keys, "tab", "journeys")
	}
	keys = append(keys, "esc", "quit")
	return a.header("") + "\n" + body + "\n" + a.footer(keys...)
}

func (h *home) menuView(width, height int) string {
	a, s := h.a, h.a.s
	inner := width - 4
	h.follow()
	shown := h.shown()
	searching := h.search.Value() != ""
	nextName, _, why := h.next()
	var lines []string
	// The next step, first.
	if j := a.journey(nextName); j != nil {
		lines = append(lines,
			s.Muted.Render("NEXT")+"  "+s.Chip(j.Name, s.P.Accent2)+" "+s.Faint.Render("ctrl+n"),
			s.Text.Render(truncate(why, inner)), "")
	}
	search := h.search.View()
	lines = append(lines, s.Accent.Render("⌕")+search, "")
	type row struct {
		text string
		sel  bool
	}
	var rows []row
	section := "\x00"
	nameW := 12
	for i, j := range shown {
		if j.Section != section && !searching {
			section = j.Section
			if len(rows) > 0 {
				rows = append(rows, row{"", false})
			}
			rows = append(rows, row{s.Muted.Render(strings.ToUpper(or(section, "more"))), false})
		}
		sel := i == h.sel && !h.machines
		name := fmt.Sprintf("%-*s", nameW, j.Name)
		desc := truncate(j.Desc, inner-nameW-3)
		var t string
		if sel {
			t = s.Accent.Render("▌") + " " + s.Title.Render(name) + " " + s.Text.Render(desc)
		} else {
			t = "  " + s.Text.Render(name) + " " + s.Faint.Render(desc)
		}
		rows = append(rows, row{t, sel})
	}
	if len(shown) == 0 {
		rows = append(rows, row{s.Muted.Render("  nothing matches"), false})
	}
	// Scroll so the chosen journey shows.
	avail := height - len(lines) - 2
	selRow := 0
	for i, r := range rows {
		if r.sel {
			selRow = i
		}
	}
	start := 0
	if len(rows) > avail && avail > 0 {
		start = min(max(selRow-avail/2, 0), len(rows)-avail)
	}
	for i := start; i < len(rows) && i-start < avail; i++ {
		lines = append(lines, rows[i].text)
	}
	style := s.PanelFocused
	if h.machines {
		style = s.Panel
	}
	return style.Width(width).Height(height).Render(strings.Join(lines, "\n"))
}

func (h *home) dashView(width, height int) string {
	a, s := h.a, h.a.s
	inner := width - 4
	var b []string
	if !a.ws.InFleet {
		b = append(b, s.Heading.Render("No fleet here"), "",
			s.Text.Render("A fleet repo holds your machines, people and secrets."),
			s.Text.Render("Choose ")+s.Key.Render("new")+s.Text.Render(" to make one from the template,"),
			s.Text.Render("or run this inside one."))
		return s.Panel.Width(width).Height(height).Render(strings.Join(b, "\n"))
	}
	status := ""
	if a.loading > 0 {
		status = "  " + a.spin.View() + s.Muted.Render(" asking Nix")
	} else if a.factErr != "" {
		status = "  " + s.Err.Render("✗ ") + s.Muted.Render(truncate(a.factErr, inner-12))
	}
	b = append(b, s.Heading.Render("Machines")+s.Faint.Render(fmt.Sprintf("  %d", len(a.fleet.Machines)))+status)
	if len(a.fleet.Machines) == 0 {
		b = append(b, s.Muted.Render("  none yet: add one"))
	}
	for i, m := range a.fleet.Machines {
		f, known := a.facts[m]
		glyph, state := s.Faint.Render("○"), s.Muted.Render("…")
		if known {
			switch {
			case f.Installed:
				glyph, state = s.Ok.Render("●"), s.Ok.Render("installed")
			case f.Ready && f.Adopted:
				glyph, state = s.Ok.Render("●"), s.Ok.Render("adopted")
			case f.Ready:
				glyph, state = s.Info.Render("◐"), s.Info.Render("hardware recorded")
			default:
				glyph, state = s.Warn.Render("○"), s.Warn.Render("not installed")
			}
		}
		name, bar := s.Text.Bold(true).Render(fmt.Sprintf("%-14s", m)), " "
		if h.machines && i == h.msel {
			name, bar = s.Title.Render(fmt.Sprintf("%-14s", m)), s.Accent.Render("▌")
		}
		b = append(b, bar+glyph+" "+name+" "+state)
		if known {
			var tags []string
			// How it is kept: only by the fleet, by the fleet and on itself, or on its own.
			switch {
			case f.Kind == "local":
				tags = append(tags, s.Badge("local", s.P.Warn))
			case f.Sealed:
				tags = append(tags, s.Badge("sealed", s.P.Info))
			default:
				tags = append(tags, s.Badge("open", s.P.Ok))
			}
			if f.Tailscale {
				tags = append(tags, s.Badge("tailnet", s.P.Info))
			}
			if f.SSH {
				t := "openssh"
				if f.LAN {
					t += " + lan"
				}
				tags = append(tags, s.Badge(t, s.P.Accent))
			}
			if f.Fallback {
				tags = append(tags, s.Badge("break-glass", s.P.Warn))
			}
			if f.Encrypt {
				tags = append(tags, s.Badge("encrypted", s.P.Ok))
			}
			if !f.Adopted {
				tags = append(tags, s.Faint.Render(f.Loader))
			}
			b = append(b, "     "+strings.Join(tags, "  "))
		}
	}
	b = append(b, "", s.Heading.Render("People")+s.Faint.Render(fmt.Sprintf("  %d", len(a.fleet.People))))
	var ppl []string
	for _, p := range a.fleet.People {
		if p.Admin {
			ppl = append(ppl, s.Accent.Render("◆ ")+s.Text.Bold(true).Render(p.Name))
		} else {
			ppl = append(ppl, s.Text.Render(p.Name))
		}
	}
	b = append(b, wrapJoin(ppl, s.Faint.Render(" · "), inner, "  ")...)
	if len(a.fleet.Networks) > 0 {
		b = append(b, "", s.Heading.Render("Wi-Fi")+"  "+s.Text.Render(strings.Join(a.fleet.Networks, ", ")))
	}
	if len(a.secrets) > 0 {
		b = append(b, "", s.Heading.Render("Secrets"))
		var sec []string
		for _, x := range a.secrets {
			if x.Stored {
				sec = append(sec, s.Ok.Render("✓ ")+s.Text.Render(x.Name))
			} else {
				sec = append(sec, s.Err.Render("✗ ")+s.Text.Render(x.Name)+s.Err.Render(" missing"))
			}
		}
		b = append(b, wrapJoin(sec, "   ", inner, "  ")...)
	}
	if a.fleet.TimeZone != "" {
		b = append(b, "", s.Faint.Render("time zone ")+s.Muted.Render(a.fleet.TimeZone)+
			s.Faint.Render("   ◆ administrator"))
	}
	// About the chosen journey, at the bottom.
	if j := h.chosen(); j != nil && !h.machines {
		about := h.about(j, inner)
		if pad := height - 2 - len(b) - len(about); pad > 0 {
			b = append(b, make([]string, pad)...)
		}
		b = append(b, about...)
	}
	if len(b) > height-2 {
		b = b[:height-2]
	}
	style := s.Panel
	if h.machines {
		style = s.PanelFocused
	}
	return style.Width(width).Height(height).Render(strings.Join(b, "\n"))
}

// about: what a journey does, asks and changes.
func (h *home) about(j *Journey, width int) []string {
	s := h.a.s
	out := []string{s.Faint.Render(strings.Repeat("─", width)), s.Title.Render(j.Name)}
	for _, l := range wrap(j.Desc, width) {
		out = append(out, s.Text.Render(l))
	}
	var asks []string
	secrets := false
	for _, q := range j.Questions {
		if q.Secret() {
			secrets = true
		} else {
			asks = append(asks, q.Name)
		}
	}
	meta := fmt.Sprintf("%d steps", len(j.Steps))
	if len(asks) > 0 {
		meta = "asks " + strings.Join(asks, ", ") + " · " + meta
	}
	out = append(out, s.Muted.Render(truncate(meta, width)))
	var flags []string
	if secrets {
		flags = append(flags, s.Badge("secrets typed on the form, never saved", s.P.Accent))
	}
	if j.Confirm != "" {
		if j.Wipe {
			flags = append(flags, s.Badge("erases a disk: you confirm by name", s.P.Err))
		} else {
			flags = append(flags, s.Badge("replaces a system: you confirm by name", s.P.Warn))
		}
	}
	if n := h.a.ws.Done(j); n > 0 {
		flags = append(flags, s.Badge(fmt.Sprintf("resumes at step %d", n+1), s.P.Info))
	}
	return append(out, flags...)
}

// wrap: text in lines no wider than width.
func wrap(text string, width int) []string {
	var lines []string
	cur := ""
	for _, w := range strings.Fields(text) {
		if cur != "" && lipgloss.Width(cur+" "+w) > width {
			lines = append(lines, cur)
			cur = w
		} else if cur == "" {
			cur = w
		} else {
			cur += " " + w
		}
	}
	if cur != "" {
		lines = append(lines, cur)
	}
	return lines
}

// wrapJoin: items joined by sep, in lines no wider than width.
func wrapJoin(items []string, sep string, width int, indent string) []string {
	var lines []string
	cur := indent
	for i, it := range items {
		add := it
		if i > 0 && cur != indent {
			add = sep + it
		}
		if lipgloss.Width(cur+add) > width && cur != indent {
			lines = append(lines, cur)
			cur, add = indent, it
		}
		cur += add
	}
	if cur != indent {
		lines = append(lines, cur)
	}
	return lines
}

func truncate(s string, n int) string {
	if n <= 1 {
		return ""
	}
	if lipgloss.Width(s) <= n {
		return s
	}
	r := []rune(s)
	for len(r) > 0 && lipgloss.Width(string(r)) > n-1 {
		r = r[:len(r)-1]
	}
	return string(r) + "…"
}
