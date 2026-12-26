package main

// A journey's questions as one huh form: shift+tab goes back to any earlier answer, a list's
// lines are made again when an earlier answer changes, and secrets are typed (masked, a
// password twice) on the same form, so a typo in one is fixed like any other answer. Secrets
// stay in memory: they are never written to the workspace.

import (
	"errors"
	"slices"
	"strings"

	tea "charm.land/bubbletea/v2"
	"charm.land/huh/v2"
)

// maxEach: the most fields one secret question has (one per line of its `each` command).
const maxEach = 16

// lister: the lines of a command, run with the answers given so far.
type lister func(cmd string, answers map[string]string) []string

type askForm struct {
	form    *huh.Form
	lists   []*huh.Select[string]
	back    *bool // the key pressed was shift+tab: checks let you leave a field backwards
	results func() (plain, secrets map[string]string)
}

// newAskForm: the form for these questions. given: the answers so far (also those not asked
// here); known: the secrets already typed in this session.
func newAskForm(qs []Question, given, known map[string]string, list lister, s Styles, dark bool, width int) *askForm {
	vals := make([]string, len(qs))  // each question's answer
	typed := make([]string, len(qs)) // what was typed after a "…" line
	answerOf := func(i int) string {
		if strings.HasSuffix(vals[i], "…") {
			return joinTyped(strings.TrimSuffix(vals[i], "…"), typed[i])
		}
		return vals[i]
	}
	// The answers before question i: those given, then those on this form (never secrets).
	so := func(i int) map[string]string {
		a := map[string]string{}
		for k, v := range given {
			a[k] = v
		}
		for j := 0; j < i; j++ {
			if !qs[j].Secret() {
				a[qs[j].Name] = answerOf(j)
			}
		}
		return a
	}
	back := new(bool)
	var groups []*huh.Group
	var lists []*huh.Select[string]
	type secretField struct {
		name  func() string
		value *string
	}
	var secrets []secretField
	for i, q := range qs {
		vals[i] = given[q.Name]
		switch q.How {
		case "choose":
			sel := huh.NewSelect[string]().Title(q.Text).Options(huh.NewOptions(q.Options...)...).Value(&vals[i])
			groups = append(groups, huh.NewGroup(sel))
		case "filter":
			// The list now, from the answers so far, and again whenever an earlier one changes.
			lines := list(q.Cmd, so(i))
			vals[i], typed[i] = pick(lines, given[q.Name])
			before := vals[:i:i]
			sel := huh.NewSelect[string]().Height(14).Filtering(true).
				Options(options(lines)...).
				OptionsFunc(func() []huh.Option[string] { return options(list(q.Cmd, so(i))) }, &before).
				Value(&vals[i])
			lists = append(lists, sel)
			groups = append(groups,
				// The question is the group's title: while searching, the field's own title is
				// the search line.
				huh.NewGroup(sel).Title(q.Text),
				huh.NewGroup(huh.NewInput().Title(q.Text).Description("Type the rest").Value(&typed[i])).
					WithHideFunc(func() bool { return !strings.HasSuffix(vals[i], "…") }))
		case "secret", "password":
			names := secretNames(q, func() map[string]string { return so(i) }, list)
			first := names()
			prefix, _, _ := strings.Cut(q.Name, "*")
			for k := 0; k < maxEach; k++ {
				name := func() string {
					if n := names(); k < len(n) {
						return n[k]
					}
					return ""
				}
				was := "" // the name this field was made for: its known value is that name's
				if k < len(first) {
					was = first[k]
				}
				v, again := new(string), new(string)
				*v, *again = known[was], known[was]
				title := func() string {
					t := expand(q.Text, so(i))
					return strings.ReplaceAll(t, "*", strings.TrimPrefix(name(), prefix))
				}
				desc := "Hidden as you type. Never saved: it goes straight to where it is used."
				fields := []huh.Field{huh.NewInput().TitleFunc(title, &vals).Description(desc).
					EchoMode(huh.EchoModePassword).Value(v).
					Validate(func(s string) error {
						switch {
						case *back:
							return nil
						case s == "":
							return errors.New("type it (it is never saved)")
						case name() != was && s == known[was]:
							return errors.New("this field is for another name now: type its own")
						}
						return nil
					})}
				if q.How == "password" {
					fields = append(fields, huh.NewInput().Title("Type it again").EchoMode(huh.EchoModePassword).Value(again).
						Validate(func(s string) error {
							if !*back && s != *v {
								return errors.New("the two entries differ")
							}
							return nil
						}))
				}
				groups = append(groups, huh.NewGroup(fields...).WithHideFunc(func() bool { return name() == "" }))
				secrets = append(secrets, secretField{name, v})
			}
		default:
			groups = append(groups, huh.NewGroup(huh.NewInput().Title(q.Text).Value(&vals[i])))
		}
	}
	f := huh.NewForm(groups...).WithTheme(formTheme(dark)).WithShowHelp(true).WithWidth(width)
	return &askForm{form: f, lists: lists, back: back, results: func() (map[string]string, map[string]string) {
		plain := map[string]string{}
		for i, q := range qs {
			if !q.Secret() {
				plain[q.Name] = answerOf(i)
			}
		}
		sec := map[string]string{}
		for _, s := range secrets {
			if n := s.name(); n != "" {
				sec[n] = *s.value
			}
		}
		return plain, sec
	}}
}

func (a *askForm) Init() tea.Cmd {
	// huh draws a list only after a message: nudge it once, or a first list stays empty.
	return tea.Batch(a.form.Init(), func() tea.Msg { return nudge{} })
}

type nudge struct{}

func (a *askForm) Update(msg tea.Msg) tea.Cmd {
	if k, ok := msg.(tea.KeyPressMsg); ok {
		*a.back = k.String() == "shift+tab"
	}
	f, cmd := a.form.Update(msg)
	a.form = f.(*huh.Form)
	// huh stops searching a list each time it loads it: typing searches at once, as you expect.
	if s, ok := a.form.GetFocusedField().(*huh.Select[string]); ok && slices.Contains(a.lists, s) {
		s.Filtering(true)
	}
	return cmd
}

func (a *askForm) View() string { return a.form.View() }

func (a *askForm) Done() bool      { return a.form.State == huh.StateCompleted }
func (a *askForm) Cancelled() bool { return a.form.State == huh.StateAborted }

// options: a list's lines, shown with their tabs as spaces (the answer is the line itself).
func options(lines []string) []huh.Option[string] {
	o := make([]huh.Option[string], len(lines))
	for i, l := range lines {
		o[i] = huh.NewOption(untab(l), l)
	}
	return o
}

// untab: tabs as spaces, to the next multiple of 8.
func untab(s string) string {
	if !strings.Contains(s, "\t") {
		return s
	}
	var b strings.Builder
	col := 0
	for _, r := range s {
		if r == '\t' {
			n := 8 - col%8
			b.WriteString(strings.Repeat(" ", n))
			col += n
			continue
		}
		b.WriteRune(r)
		col++
	}
	return b.String()
}

// secretNames: the names of a secret question's fields, from the answers so far. Its `each`
// command runs again only when an answer it names ($name) changes.
func secretNames(q Question, so func() map[string]string, list lister) func() []string {
	cache := map[string][]string{}
	return func() []string {
		if q.Cmd == "" {
			return []string{q.Name}
		}
		a := so()
		// Only the answers the command names: typing another answer runs nothing.
		var keys []string
		for _, m := range varRef.FindAllStringSubmatch(q.Cmd, -1) {
			keys = append(keys, m[1]+"="+a[m[1]])
		}
		slices.Sort(keys)
		key := strings.Join(keys, "\n")
		if _, ok := cache[key]; !ok {
			var n []string
			for _, l := range list(q.Cmd, a) {
				if len(n) < maxEach {
					n = append(n, strings.ReplaceAll(q.Name, "*", l))
				}
			}
			cache[key] = n
		}
		return cache[key]
	}
}

// pick finds an answer among a list's lines: the line itself, or a "…" line and what was typed.
func pick(lines []string, a string) (line, typed string) {
	for _, l := range lines {
		if l == a {
			return l, ""
		}
	}
	for _, l := range lines {
		if p := strings.TrimSuffix(l, "…"); p != l && strings.HasPrefix(a, joinTyped(p, "")) && a != "" {
			return l, strings.TrimPrefix(a, joinTyped(p, ""))
		}
	}
	return a, ""
}

// joinTyped: a "…" line's text, then what was typed after it. A line ending in "/" (or only "…")
// is a path to go on with, so nothing separates them; otherwise a space does ("set" + "true").
func joinTyped(prefix, typed string) string {
	if prefix == "" || strings.HasSuffix(prefix, "/") {
		return prefix + typed
	}
	return prefix + " " + typed
}
