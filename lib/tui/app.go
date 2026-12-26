package main

// The guided fleet, as a full-screen terminal app: home (your fleet and what to do next),
// then a journey's form, its review, and its run.

import (
	"os"
	"path/filepath"
	"strings"

	"charm.land/bubbles/v2/spinner"
	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
)

type screen int

const (
	homeScreen screen = iota
	formScreen
	reviewScreen
	runScreen
)

type app struct {
	ws       *Workspace
	journeys []*Journey
	s        Styles
	dark     bool
	w, h     int
	screen   screen
	direct   bool // started with a journey: quit when it is done

	fleet   Fleet
	facts   map[string]Facts
	factErr string
	secrets []SecretState
	loading int // background loads still running
	spin    spinner.Model

	home   *home
	j      *Journey
	ans    map[string]string            // the journey's answers
	known  map[string]map[string]string // secrets typed this session, by journey
	form   *askForm
	review *review
	run    *run
	toast  string
}

func newApp(ws *Workspace, js []*Journey) *app {
	a := &app{ws: ws, journeys: js, dark: true, known: map[string]map[string]string{}}
	a.s = newStyles(a.dark)
	a.spin = spinner.New(spinner.WithSpinner(spinner.MiniDot))
	a.home = newHome(a)
	a.fleet = loadFleet(ws.Root)
	return a
}

func (a *app) Init() tea.Cmd {
	cmds := []tea.Cmd{tea.RequestBackgroundColor, a.spin.Tick, a.refresh()}
	if a.screen == formScreen && a.form != nil {
		cmds = append(cmds, a.form.Init())
	}
	return tea.Batch(cmds...)
}

// refresh: read the fleet again, and start the background loads.
func (a *app) refresh() tea.Cmd {
	a.fleet = loadFleet(a.ws.Root)
	if !a.ws.InFleet || a.fleet.VCS == "" {
		return nil
	}
	a.loading = 2
	return tea.Batch(loadFacts(a.ws), loadSecrets(a.ws))
}

func (a *app) journey(name string) *Journey {
	for _, j := range a.journeys {
		if j.Name == name {
			return j
		}
	}
	return nil
}

// start a journey: ask what is missing (secrets are never kept, so they are asked each run),
// else go to its review. sets: answers given up front (the command line, or a machine's action).
func (a *app) start(j *Journey, sets map[string]string) tea.Cmd {
	a.j = j
	a.ans = a.ws.Answers(j)
	changed := false
	for k, v := range sets {
		if a.ans[k] != v {
			a.ans[k], changed = v, true
		}
	}
	if changed {
		a.ws.SaveAnswers(j, a.ans)
		a.ws.SetDone(j, 0)
	}
	if a.known[j.Name] == nil {
		a.known[j.Name] = map[string]string{}
	}
	var ask []Question
	for _, q := range j.Questions {
		if _, ok := a.ans[q.Name]; !ok && !q.Secret() {
			ask = append(ask, q)
		}
	}
	// Secrets: asked when a step still to run may need them.
	if a.ws.Done(j) < len(j.Steps) && len(a.known[j.Name]) == 0 {
		for _, q := range j.Questions {
			if q.Secret() {
				ask = append(ask, q)
			}
		}
	}
	if len(ask) == 0 {
		return a.toReview()
	}
	return a.ask(ask)
}

func (a *app) ask(qs []Question) tea.Cmd {
	a.screen = formScreen
	a.form = newAskForm(qs, a.ans, a.known[a.j.Name], func(cmd string, ans map[string]string) []string {
		return a.ws.List(cmd, ans)
	}, a.s, a.dark, min(max(a.w-6, 40), 100))
	return a.form.Init()
}

func (a *app) toReview() tea.Cmd {
	a.screen = reviewScreen
	a.review = newReview(a)
	return a.review.Init()
}

func (a *app) toHome() tea.Cmd {
	if a.direct {
		return tea.Quit
	}
	a.screen = homeScreen
	a.j, a.form, a.review, a.run = nil, nil, nil, nil
	return a.refresh()
}

func (a *app) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch m := msg.(type) {
	case tea.BackgroundColorMsg:
		a.dark = m.IsDark()
		a.s = newStyles(a.dark)
		if a.form != nil {
			a.form.form.WithTheme(formTheme(a.dark))
		}
		return a, nil
	case tea.WindowSizeMsg:
		a.w, a.h = m.Width, m.Height
		if a.w <= 0 || a.h <= 0 { // a terminal that has no size
			a.w, a.h = 100, 30
		}
		if a.form != nil {
			a.form.form.WithWidth(min(a.w-6, 100))
		}
		if a.run != nil {
			a.run.resize()
		}
	case spinner.TickMsg:
		var cmd tea.Cmd
		a.spin, cmd = a.spin.Update(m)
		return a, cmd
	case factsMsg:
		a.facts, a.factErr = m.facts, m.err
		a.loading--
		return a, nil
	case secretsMsg:
		a.secrets = m
		a.loading--
		return a, nil
	case tea.KeyPressMsg:
		if m.String() == "ctrl+c" && a.screen != runScreen {
			return a, tea.Quit
		}
	}
	switch a.screen {
	case homeScreen:
		return a, a.home.Update(msg)
	case formScreen:
		if k, ok := msg.(tea.KeyPressMsg); ok && k.String() == "esc" {
			return a, a.leaveForm()
		}
		cmd := a.form.Update(msg)
		switch {
		case a.form.Done():
			plain, sec := a.form.results()
			before := strings.Join(sortedPairs(a.ans), "\n")
			for k, v := range plain {
				a.ans[k] = v
			}
			if strings.Join(sortedPairs(a.ans), "\n") != before {
				a.ws.SetDone(a.j, 0)
			}
			a.ws.SaveAnswers(a.j, a.ans)
			for k, v := range sec {
				a.known[a.j.Name][k] = v
			}
			return a, a.toReview()
		case a.form.Cancelled():
			return a, a.leaveForm()
		}
		return a, cmd
	case reviewScreen:
		return a, a.review.Update(msg)
	case runScreen:
		return a, a.run.Update(msg)
	}
	return a, nil
}

// leaveForm: back to the review when every answer is there, else home.
func (a *app) leaveForm() tea.Cmd {
	for _, q := range a.j.Plain() {
		if _, ok := a.ans[q.Name]; !ok {
			if a.direct { // nothing to go back to: only ctrl+c leaves
				return nil
			}
			return a.toHome()
		}
	}
	return a.toReview()
}

func (a *app) View() tea.View {
	var body string
	if a.w == 0 {
		body = ""
	} else {
		switch a.screen {
		case homeScreen:
			body = a.home.View()
		case formScreen:
			body = a.formView()
		case reviewScreen:
			body = a.review.View()
		case runScreen:
			body = a.run.View()
		}
	}
	v := tea.NewView(body)
	v.AltScreen = true
	v.WindowTitle = "fleet"
	if a.j != nil {
		v.WindowTitle = "fleet · " + a.j.Name
	}
	if a.run != nil {
		v.ProgressBar = a.run.progressBar()
	}
	return v
}

// header: the top line of every screen.
func (a *app) header(crumb string) string {
	s := a.s
	logo := gradient(" ⎈ fleet ", s.P.Accent, s.P.Accent2)
	where := s.Muted.Render(tilde(a.ws.Root))
	if crumb != "" {
		where = s.Faint.Render("›") + " " + s.Text.Bold(true).Render(crumb) + "  " + where
	}
	right := ""
	if a.ws.InFleet {
		vcs := a.fleet.VCS
		if vcs == "" {
			right = s.Chip("no version control", s.P.Warn)
		} else {
			right = s.Chip(vcs, s.P.Accent)
		}
	}
	gap := a.w - lipgloss.Width(logo) - lipgloss.Width(where) - lipgloss.Width(right) - 2
	if gap < 1 {
		gap = 1
	}
	line := logo + " " + where + strings.Repeat(" ", gap) + right
	rule := s.Faint.Render(strings.Repeat("─", max(a.w, 1)))
	return line + "\n" + rule
}

// footer: the keys of a screen, as "key what" pairs.
func (a *app) footer(keys ...string) string {
	var parts []string
	for i := 0; i+1 < len(keys); i += 2 {
		parts = append(parts, a.s.Key.Render(keys[i])+" "+a.s.Muted.Render(keys[i+1]))
	}
	return " " + strings.Join(parts, a.s.Faint.Render("  ·  "))
}

func (a *app) formView() string {
	s := a.s
	title := s.Heading.Render(a.j.Name) + "  " + s.Muted.Render(a.j.Desc)
	hint := s.Faint.Render("shift+tab goes back to any answer · esc leaves · nothing runs until you choose Run")
	body := lipgloss.NewStyle().Padding(1, 2).Render(title + "\n" + hint + "\n\n" + a.form.View())
	return a.header(a.j.Name) + "\n" + body
}

func tilde(p string) string {
	home := os.Getenv("HOME")
	if home != "" && (p == home || strings.HasPrefix(p, home+string(filepath.Separator))) {
		return "~" + p[len(home):]
	}
	return p
}

func sortedPairs(m map[string]string) []string {
	var l []string
	for k, v := range m {
		l = append(l, k+"="+v)
	}
	sortStrings(l)
	return l
}
