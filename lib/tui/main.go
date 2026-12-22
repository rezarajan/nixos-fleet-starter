// fleet-guide: the guided `fleet`.
//
//	fleet [<journey>] [name=value ...] [--yes] [--fresh]
//
// In a terminal: a full-screen app (home, then a journey's form, review and run). With --yes,
// or without a terminal: the journey runs as plain output, its answers from the command line
// and the workspace. The journeys are data: $FLEET_GUIDE_JOURNEYS (scripts/journeys.txt).
// Steps run in the fleet repo, in a clean environment, with only $FLEET_GUIDE_PATH's programs.
package main

import (
	"fmt"
	"os"
	"slices"
	"strings"

	tea "charm.land/bubbletea/v2"
	"github.com/charmbracelet/x/term"
)

func main() { os.Exit(guide(os.Args[1:])) }

func guide(args []string) int {
	journeys, err := parseJourneys(os.Getenv("FLEET_GUIDE_JOURNEYS"))
	if err != nil {
		fail("%v", err)
		return 2
	}
	var name string
	yes, fresh := false, false
	sets := map[string]string{}
	for _, a := range args {
		switch {
		case a == "--yes":
			yes = true
		case a == "--fresh":
			fresh = true
		case a == "-h" || a == "--help":
			fmt.Println("usage: fleet [<journey>] [name=value ...] [--yes] [--fresh]")
			for _, j := range journeys {
				fmt.Printf("  %-12s %s\n", j.Name, j.Desc)
			}
			return 0
		case strings.Contains(a, "="):
			k, v, _ := strings.Cut(a, "=")
			sets[k] = v
		default:
			name = a
		}
	}
	ws, err := openWorkspace()
	if err != nil {
		fail("%v", err)
		return 2
	}
	defer ws.Close()
	var j *Journey
	if name != "" {
		for _, x := range journeys {
			if x.Name == name {
				j = x
			}
		}
		if j == nil {
			fail("no journey %q (fleet --help lists them)", name)
			return 1
		}
		if fresh {
			ws.SetDone(j, 0)
		}
	}
	interactive := term.IsTerminal(os.Stdin.Fd()) && term.IsTerminal(os.Stderr.Fd())
	if j != nil && (yes || !interactive) {
		answers := ws.Answers(j)
		changed := false
		for k, v := range sets {
			if answers[k] != v {
				answers[k], changed = v, true
			}
		}
		if changed {
			ws.SaveAnswers(j, answers)
			ws.SetDone(j, 0)
		}
		return runPlain(ws, j, answers, yes)
	}
	if !interactive {
		fail("name a journey to run it without a terminal: fleet <journey> name=value ... --yes")
		return 1
	}
	a := newApp(ws, journeys)
	if j != nil {
		a.direct = true
		a.start(j, sets)
	}
	p := tea.NewProgram(a, tea.WithOutput(os.Stderr))
	if _, err := p.Run(); err != nil {
		fail("%v", err)
		return 1
	}
	if a.run != nil && a.run.failed {
		return 1
	}
	return 0
}

func sortStrings(l []string) { slices.Sort(l) }
