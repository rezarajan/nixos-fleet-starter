// fleet-ask: the questions of a journey, as one form (charmbracelet/huh), so you can go back
// to any earlier answer (shift+tab) before the journey runs. Used by fleet-guide.
//
//	fleet-ask < questions.json > answers
//
// Each question is {name, question, how, options, cmd, value}: how is "input" (typed),
// "choose" (one of options) or "filter" (a searchable list, the lines of cmd; a line ending in
// "…" is typed: the answer is that line, then what you type). value is the current answer.
// A list command runs as `$FLEET_ASK_LIST <cmd> <name=value>...`, with the answers so far
// ($FLEET_ASK_LIST is a command line: its words are split on spaces).
// Prints name=value, one per line. Exits 1 if the form is left (ctrl+c).
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"slices"
	"strings"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/huh"
)

type question struct {
	Name     string   `json:"name"`
	Question string   `json:"question"`
	How      string   `json:"how"`
	Options  []string `json:"options"`
	Cmd      string   `json:"cmd"`
	Value    string   `json:"value"`
}

// lister runs a question's list command with the answers so far, and returns its lines.
type lister func(cmd string, answers []string) []string

func shellList(cmd string, answers []string) []string {
	argv := append(append(strings.Fields(os.Getenv("FLEET_ASK_LIST")), cmd), answers...)
	if len(argv) < 2 {
		return nil
	}
	out, _ := exec.Command(argv[0], argv[1:]...).Output()
	var lines []string
	for _, l := range strings.Split(string(out), "\n") {
		if l = strings.TrimSpace(l); l != "" {
			lines = append(lines, l)
		}
	}
	return lines
}

// model runs a form, working around two things huh does with lists: it draws a list only after
// a message, so it is nudged once at the start (a first question would stay empty until a key
// is pressed); and it stops searching a list each time it loads it, so the list with the focus
// is put back to searching after every message (typing searches at once, as with gum filter).
type model struct {
	f     *huh.Form
	lists []*huh.Select[string]
}

type nudge struct{}

func (m model) Init() tea.Cmd {
	return tea.Batch(m.f.Init(), func() tea.Msg { return nudge{} })
}

func (m model) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	if w, ok := msg.(tea.WindowSizeMsg); ok && w.Width <= 0 { // a terminal that has no size
		msg = tea.WindowSizeMsg{Width: 80, Height: 24}
	}
	f, cmd := m.f.Update(msg)
	m.f = f.(*huh.Form)
	if s, ok := m.f.GetFocusedField().(*huh.Select[string]); ok && slices.Contains(m.lists, s) {
		s.Filtering(true)
	}
	return m, cmd
}

func (m model) View() string { return m.f.View() }

// form builds the form; answers() reads the answers once it is done.
func form(qs []question, list lister) (model, func() []string) {
	vals := make([]string, len(qs))  // the answer to each question
	typed := make([]string, len(qs)) // what was typed after a "…" line
	so := func(i int) []string {     // the answers before question i, as name=value
		var a []string
		for j := 0; j < i; j++ {
			a = append(a, qs[j].Name+"="+answer(vals[j], typed[j]))
		}
		return a
	}
	var groups []*huh.Group
	var lists []*huh.Select[string]
	for i, q := range qs {
		i, q := i, q
		vals[i] = q.Value
		switch q.How {
		case "choose":
			groups = append(groups, huh.NewGroup(huh.NewSelect[string]().Title(q.Question).
				Options(huh.NewOptions(q.Options...)...).Value(&vals[i])))
		case "filter":
			// The list now, from the answers given so far (huh loads OptionsFunc only after a
			// key), and again whenever an earlier answer changes.
			lines := list(q.Cmd, so(i))
			vals[i], typed[i] = pick(lines, q.Value) // a typed answer: its "…" line, and the text
			before := vals[:i:i]
			sel := huh.NewSelect[string]().Height(15).Filtering(true).
				Options(huh.NewOptions(lines...)...).
				OptionsFunc(func() []huh.Option[string] { return huh.NewOptions(list(q.Cmd, so(i))...) }, &before).
				Value(&vals[i])
			lists = append(lists, sel)
			groups = append(groups,
				// The question is the group's title: while searching, the field's own title
				// line is the search.
				huh.NewGroup(sel).Title(q.Question),
				huh.NewGroup(huh.NewInput().Title(q.Question).Description("Type the rest").Value(&typed[i])).
					WithHideFunc(func() bool { return !strings.HasSuffix(vals[i], "…") }))
		default:
			groups = append(groups, huh.NewGroup(huh.NewInput().Title(q.Question).Value(&vals[i])))
		}
	}
	f := huh.NewForm(groups...)
	f.SubmitCmd, f.CancelCmd = tea.Quit, tea.Quit
	return model{f, lists}, func() []string { return so(len(qs)) }
}

// pick finds an answer among a list's lines: the line itself, or a "…" line and what was typed.
func pick(lines []string, a string) (line, typed string) {
	for _, l := range lines {
		if l == a {
			return l, ""
		}
	}
	for _, l := range lines {
		if p := strings.TrimSuffix(l, "…"); p != l && strings.HasPrefix(a, p+" ") {
			return l, strings.TrimPrefix(a, p+" ")
		}
	}
	return a, ""
}

// answer: a list line, or a "…" line followed by what was typed.
func answer(v, typed string) string {
	if strings.HasSuffix(v, "…") {
		return strings.TrimSuffix(v, "…") + " " + typed
	}
	return v
}

func main() {
	var qs []question
	if err := json.NewDecoder(os.Stdin).Decode(&qs); err != nil {
		fmt.Fprintln(os.Stderr, "fleet-ask:", err)
		os.Exit(2)
	}
	// The form talks to the terminal: stdin brought the questions, stdout takes the answers.
	tty, err := os.Open("/dev/tty")
	if err != nil {
		fmt.Fprintln(os.Stderr, "fleet-ask: needs a terminal")
		os.Exit(2)
	}
	m, answers := form(qs, shellList)
	if _, err := tea.NewProgram(m, tea.WithInput(tty), tea.WithOutput(os.Stderr)).Run(); err != nil {
		fmt.Fprintln(os.Stderr, "fleet-ask:", err)
		os.Exit(2)
	}
	if m.f.State != huh.StateCompleted { // left with ctrl+c
		os.Exit(1)
	}
	for _, a := range answers() {
		fmt.Println(a)
	}
}
