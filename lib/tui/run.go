package main

// Run: the journey's steps, one after another, as you watch. A running step shows its phases
// (the `==>` lines fleet prints) and its output live; a step that needs your terminal (sudo,
// tty:) gets it, then comes back here. A failed step says what failed, keeps its output, and
// can be run again once you have fixed the cause.

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"os/exec"
	"strings"
	"syscall"
	"time"

	"charm.land/bubbles/v2/viewport"
	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
)

type stepState int

const (
	pending stepState = iota
	running
	succeeded
	failed
	skipped // done in an earlier run
	waiting // a `you:` step: waiting for you
)

type phase struct {
	title   string
	details []string // its ✓ and ! lines
	state   stepState
	start   time.Time
	took    time.Duration
}

type stepRun struct {
	state  stepState
	start  time.Time
	took   time.Duration
	phases []phase
	log    []string
	err    string
}

type run struct {
	a      *app
	steps  []stepRun
	cur    int
	start  time.Time
	events chan tea.Msg
	cancel context.CancelFunc
	cmd    *exec.Cmd
	vp     viewport.Model
	full   bool // the output takes the whole screen
	follow bool
	stop   bool // ctrl+c pressed once: press again to stop
	done   bool
	failed bool
	now    time.Time
}

type lineMsg string
type stepDoneMsg struct{ err error }
type tickMsg time.Time

func (a *app) startRun() tea.Cmd {
	if err := a.ws.PutSecrets(a.known[a.j.Name]); err != nil {
		a.toast = err.Error()
		return nil
	}
	r := &run{a: a, steps: make([]stepRun, len(a.j.Steps)), start: time.Now(), follow: true, now: time.Now()}
	r.vp = viewport.New()
	done := a.ws.Done(a.j)
	for i := range r.steps {
		if i < done {
			r.steps[i].state = skipped
		}
	}
	r.cur = done
	a.run, a.screen = r, runScreen
	r.resize()
	return tea.Batch(r.next(), tick())
}

func tick() tea.Cmd {
	return tea.Tick(time.Second, func(t time.Time) tea.Msg { return tickMsg(t) })
}

// next: start the current step, or finish.
func (r *run) next() tea.Cmd {
	a := r.a
	j := a.j
	if r.cur >= len(j.Steps) {
		r.done = true
		a.ws.SetDone(j, 0)
		if j.Once {
			a.ws.ForgetAnswers(j)
		}
		a.ws.Close()
		delete(a.known, j.Name)
		return nil
	}
	st := j.Steps[r.cur]
	sr := &r.steps[r.cur]
	sr.state, sr.start, sr.err, sr.phases, sr.log = running, time.Now(), "", nil, nil
	switch st.Kind {
	case "note":
		sr.log = []string{expand(st.Cmd, a.ans)}
		return func() tea.Msg { return stepDoneMsg{} }
	case "you":
		sr.state = waiting
		return nil
	case "sudo", "tty":
		var c *exec.Cmd
		if st.Kind == "sudo" {
			c = a.ws.Sudo(st.Cmd, a.ans)
		} else {
			c = a.ws.Command(context.Background(), st.Cmd, a.ans)
		}
		banner := fmt.Sprintf("\n\033[1;35m▸ %s\033[0m  (fleet comes back when it is done)\n\n", expand(st.Title, a.ans))
		c = exec.Command("/bin/sh", append([]string{"-c", `printf '%s' "$0"; exec "$@"`, banner}, c.Args...)...)
		c.Dir, c.Env = a.ws.Root, nil
		if st.Kind == "tty" {
			c.Env = a.ws.Env(a.ans)
		}
		return tea.ExecProcess(c, func(err error) tea.Msg { return stepDoneMsg{err} })
	}
	ctx, cancel := context.WithCancel(context.Background())
	r.cancel = cancel
	c := a.ws.Command(ctx, st.Cmd, a.ans)
	// Its own session, without the terminal: the app draws there. A process in it that opens
	// /dev/tty gets an error and says so, instead of the kernel stopping the whole step.
	c.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	c.Cancel = func() error { return syscall.Kill(-c.Process.Pid, syscall.SIGTERM) }
	c.WaitDelay = 5 * time.Second
	pr, pw := io.Pipe()
	c.Stdout, c.Stderr = pw, pw
	r.events = make(chan tea.Msg, 256)
	r.cmd = c
	if err := c.Start(); err != nil {
		return func() tea.Msg { return stepDoneMsg{err} }
	}
	events := r.events
	go func() {
		sc := bufio.NewScanner(pr)
		sc.Buffer(make([]byte, 64*1024), 1<<20)
		sc.Split(scanLinesCR)
		for sc.Scan() {
			events <- lineMsg(sc.Text())
		}
	}()
	go func() {
		err := c.Wait()
		pw.Close()
		time.Sleep(50 * time.Millisecond) // the last lines first
		events <- stepDoneMsg{err}
	}()
	return r.wait()
}

func (r *run) wait() tea.Cmd {
	ev := r.events
	return func() tea.Msg { return <-ev }
}

// scanLinesCR: lines ended by \n or \r (progress output redraws a line with \r).
func scanLinesCR(data []byte, atEOF bool) (int, []byte, error) {
	for i, c := range data {
		if c == '\n' || c == '\r' {
			return i + 1, data[:i], nil
		}
	}
	if atEOF && len(data) > 0 {
		return len(data), data, nil
	}
	return 0, nil, nil
}

func (r *run) Update(msg tea.Msg) tea.Cmd {
	a := r.a
	switch m := msg.(type) {
	case tickMsg:
		r.now = time.Time(m)
		if r.done || r.failed {
			return nil
		}
		return tick()
	case lineMsg:
		r.line(string(m))
		return r.wait()
	case stepDoneMsg:
		return r.finish(m.err)
	case tea.KeyPressMsg:
		key := m.String()
		if r.stop && key != "ctrl+c" {
			r.stop = false
		}
		switch key {
		case "ctrl+c":
			if r.done || r.failed {
				return tea.Quit
			}
			if !r.stop {
				r.stop = true
				return nil
			}
			if r.cancel != nil {
				r.cancel()
			}
			return nil
		case "l", "o":
			r.full = !r.full
			r.resize()
			return nil
		}
		st := r.cur < len(r.steps)
		if st && r.steps[r.cur].state == waiting {
			switch key {
			case "enter", "y":
				r.steps[r.cur].state = running
				return func() tea.Msg { return stepDoneMsg{} }
			case "esc", "n":
				return func() tea.Msg { return stepDoneMsg{fmt.Errorf("you stopped here")} }
			}
			return nil
		}
		if r.done {
			switch key {
			case "enter", "esc", "q":
				return a.toHome()
			}
		}
		if r.failed {
			switch key {
			case "r", "enter":
				r.failed = false
				return tea.Batch(r.next(), tick())
			case "e":
				a.run = nil
				return a.ask(a.j.Questions)
			case "esc", "q":
				a.ws.Close()
				return a.toHome()
			}
		}
		var cmd tea.Cmd
		r.vp, cmd = r.vp.Update(msg)
		r.follow = r.vp.AtBottom()
		return cmd
	case tea.MouseMsg:
		var cmd tea.Cmd
		r.vp, cmd = r.vp.Update(msg)
		r.follow = r.vp.AtBottom()
		return cmd
	}
	return nil
}

// line: one line of the running step's output. `==> ` starts a phase; `    ✓ ` and `    ! `
// lines belong to it.
func (r *run) line(l string) {
	sr := &r.steps[r.cur]
	if len(sr.log) > 20000 {
		sr.log = sr.log[len(sr.log)-15000:]
	}
	sr.log = append(sr.log, l)
	plain := strings.TrimSpace(stripANSI(l))
	switch {
	case strings.HasPrefix(plain, "==> "):
		sr.endPhases(succeeded)
		sr.phases = append(sr.phases, phase{title: strings.TrimPrefix(plain, "==> "), state: running, start: time.Now()})
	case len(sr.phases) > 0 && (strings.HasPrefix(plain, "✓ ") || strings.HasPrefix(plain, "! ") || strings.HasPrefix(plain, "- ")):
		p := &sr.phases[len(sr.phases)-1]
		p.details = append(p.details, plain)
	}
	r.setLog()
}

// endPhases: the running phase ends, as state.
func (sr *stepRun) endPhases(state stepState) {
	for i := range sr.phases {
		if p := &sr.phases[i]; p.state == running {
			p.state, p.took = state, time.Since(p.start)
		}
	}
}

func (r *run) finish(err error) tea.Cmd {
	a := r.a
	sr := &r.steps[r.cur]
	sr.took = time.Since(sr.start)
	r.cancel, r.cmd = nil, nil
	if err != nil {
		sr.state = failed
		sr.err = err.Error()
		if ee, ok := err.(*exec.ExitError); ok {
			sr.err = fmt.Sprintf("exited with %d", ee.ExitCode())
		}
		sr.endPhases(failed)
		// fleet's own last word on it, under the phase that failed.
		for i := len(sr.log) - 1; i >= 0 && i >= len(sr.log)-30; i-- {
			if l := strings.TrimSpace(stripANSI(sr.log[i])); strings.HasPrefix(l, "fleet: ") {
				if n := len(sr.phases); n > 0 && sr.phases[n-1].state == failed {
					sr.phases[n-1].details = append(sr.phases[n-1].details, "! "+strings.TrimPrefix(l, "fleet: "))
				}
				break
			}
		}
		r.failed, r.stop = true, false
		r.setLog()
		return nil
	}
	sr.state = succeeded
	sr.endPhases(succeeded)
	r.cur++
	a.ws.SetDone(a.j, r.cur)
	return r.next()
}

func (r *run) resize() {
	a := r.a
	w := max(a.w-4, 20)
	h := max(a.h/3, 6)
	if r.full {
		h = max(a.h-6, 6)
	}
	r.vp.SetWidth(w - 2)
	r.vp.SetHeight(h)
	r.setLog()
}

func (r *run) setLog() {
	i := min(r.cur, len(r.steps)-1)
	if i < 0 {
		return
	}
	var lines []string
	for _, l := range r.steps[i].log {
		lines = append(lines, colorLine(r.a.s, l))
	}
	r.vp.SetContent(strings.Join(lines, "\n"))
	if r.follow {
		r.vp.GotoBottom()
	}
}

// colorLine: fleet's own lines in colour (its phases, checks, warnings, errors).
func colorLine(s Styles, l string) string {
	p := strings.TrimSpace(stripANSI(l))
	switch {
	case strings.HasPrefix(p, "==> "):
		return s.Title.Render(stripANSI(l))
	case strings.HasPrefix(p, "✓ "):
		return s.Ok.Render(stripANSI(l))
	case strings.HasPrefix(p, "! "), strings.HasPrefix(p, "warning:"):
		return s.Warn.Render(stripANSI(l))
	case strings.HasPrefix(p, "fleet: "), strings.HasPrefix(p, "error:"), strings.HasPrefix(p, "✗ "):
		return s.Err.Render(stripANSI(l))
	}
	return l
}

func stripANSI(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		if s[i] == 0x1b && i+1 < len(s) && s[i+1] == '[' {
			j := i + 2
			for j < len(s) && (s[j] < 0x40 || s[j] > 0x7e) {
				j++
			}
			i = j
			continue
		}
		b.WriteByte(s[i])
	}
	return b.String()
}

func (r *run) progressBar() *tea.ProgressBar {
	n := len(r.steps)
	if n == 0 {
		return nil
	}
	done := 0
	for _, s := range r.steps {
		if s.state == succeeded || s.state == skipped {
			done++
		}
	}
	switch {
	case r.done:
		return nil
	case r.failed:
		return &tea.ProgressBar{State: tea.ProgressBarError, Value: done * 100 / n}
	}
	return &tea.ProgressBar{State: tea.ProgressBarDefault, Value: max(done*100/n, 1)}
}

func dur(d time.Duration) string {
	d = d.Round(time.Second)
	if d < time.Minute {
		return fmt.Sprintf("%ds", int(d.Seconds()))
	}
	return fmt.Sprintf("%dm%02ds", int(d.Minutes()), int(d.Seconds())%60)
}

func (r *run) View() string {
	a, s := r.a, r.a.s
	j := a.j
	w := max(a.w-4, 20)
	var b []string
	total := r.now.Sub(r.start)
	status := s.Info.Render(a.spin.View() + " running")
	switch {
	case r.done:
		status = s.Ok.Render("✓ done")
	case r.failed:
		status = s.Err.Render("✗ stopped")
	case r.cur < len(r.steps) && r.steps[r.cur].state == waiting:
		status = s.Heading.Render("◆ your turn")
	}
	b = append(b, s.Heading.Render(j.Name)+"  "+status+s.Faint.Render("  "+dur(total)))
	b = append(b, "")
	if !r.full {
		for i, st := range j.Steps {
			sr := r.steps[i]
			title := expand(st.Title, a.ans)
			var mark, line string
			took := ""
			switch sr.state {
			case pending:
				mark, line = s.Faint.Render("○"), s.Muted.Render(title)
			case skipped:
				mark, line = s.Ok.Render("✓"), s.Muted.Render(title+"  (earlier)")
			case running:
				mark, line = s.Accent.Render(a.spin.View()), s.Text.Bold(true).Render(title)
				took = dur(r.now.Sub(sr.start))
			case waiting:
				mark, line = s.Heading.Render("◆"), s.Text.Bold(true).Render(title)
			case succeeded:
				mark, line = s.Ok.Render("✓"), s.Text.Render(title)
				if sr.took >= time.Second {
					took = dur(sr.took)
				}
			case failed:
				mark, line = s.Err.Render("✗"), s.Err.Bold(true).Render(title)
				took = dur(sr.took)
			}
			b = append(b, " "+mark+" "+line+s.Faint.Render("  "+took))
			// A note: its text, under it.
			if st.Kind == "note" && (sr.state == succeeded) {
				for _, l := range strings.Split(expand(st.Cmd, a.ans), "\n") {
					b = append(b, "   "+s.Accent.Render("│ ")+s.Text.Render(l))
				}
			}
			if sr.state == waiting {
				card := lipgloss.NewStyle().Border(lipgloss.RoundedBorder()).BorderForeground(s.P.Accent2).
					Padding(0, 1).Width(min(w-6, 90)).Render(
					s.Text.Render(expand(st.Cmd, a.ans)) + "\n\n" +
						s.Key.Render("enter") + s.Muted.Render(" done, go on   ") + s.Key.Render("esc") + s.Muted.Render(" stop here"))
				b = append(b, indent(card, "   "))
			}
			// The phases of a fleet command: what it did, how long each took.
			if sr.state == running || sr.state == failed || sr.state == succeeded {
				for _, p := range sr.phases {
					var pm, pt string
					switch p.state {
					case running:
						pm, pt = s.Accent.Render(a.spin.View()), dur(r.now.Sub(p.start))
					case succeeded:
						pm = s.Ok.Render("✓")
						if p.took >= time.Second {
							pt = dur(p.took)
						}
					case failed:
						pm, pt = s.Err.Render("✗"), dur(p.took)
					}
					b = append(b, "     "+pm+" "+s.Text.Render(p.title)+s.Faint.Render("  "+pt))
					if p.state != succeeded || sr.state == failed {
						for _, d := range p.details {
							b = append(b, "         "+colorLine(s, d))
						}
					}
				}
			}
		}
		b = append(b, "")
	}
	// The output of the current (or failed) step.
	if i := min(r.cur, len(r.steps)-1); i >= 0 && len(r.steps[i].log) > 0 && j.Steps[i].Kind != "note" {
		title := s.Muted.Render(" output · " + expand(j.Steps[i].Title, a.ans) + " ")
		box := lipgloss.NewStyle().Border(lipgloss.RoundedBorder()).BorderForeground(s.P.Line).Width(w).
			Render(r.vp.View())
		b = append(b, title, box)
	}
	if r.failed {
		sr := r.steps[r.cur]
		msg := lipgloss.NewStyle().Border(lipgloss.ThickBorder(), false, false, false, true).BorderForeground(s.P.Err).
			PaddingLeft(1).Render(
			s.Err.Bold(true).Render(fmt.Sprintf("Step %d failed: %s", r.cur+1, sr.err)) + "\n" +
				s.Text.Render("Its output is above. Fix the cause, then run it again: nothing before it runs twice."))
		b = append(b, "", msg)
	}
	if r.done {
		b = append(b, "", s.Ok.Bold(true).Render("✓ "+j.Name+" is done"))
	}
	var keys []string
	switch {
	case r.done:
		keys = []string{"enter", "home", "l", "output", "ctrl+c", "quit"}
		if a.direct {
			keys = []string{"enter", "quit", "l", "output"}
		}
	case r.failed:
		keys = []string{"r", "run it again", "e", "change answers", "l", "output", "esc", "home"}
	case r.stop:
		keys = []string{"ctrl+c", "again to stop this step", "any key", "keep going"}
	default:
		keys = []string{"l", "output", "↑↓", "scroll", "ctrl+c", "stop"}
	}
	body := lipgloss.NewStyle().Padding(1, 2).Render(strings.Join(b, "\n"))
	// Keep the footer at the bottom, the latest lines in view.
	lines := strings.Split(body, "\n")
	if avail := a.h - 3; len(lines) > avail && avail > 0 {
		lines = lines[len(lines)-avail:]
	}
	return a.header(j.Name) + "\n" + strings.Join(lines, "\n") + "\n" + a.footer(keys...)
}

func indent(s, pre string) string {
	lines := strings.Split(s, "\n")
	for i := range lines {
		lines[i] = pre + lines[i]
	}
	return strings.Join(lines, "\n")
}
