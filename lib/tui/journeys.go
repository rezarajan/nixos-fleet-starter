package main

// The journeys (scripts/journeys.txt): data, read here. The format is described at the top
// of that file.

import (
	"bufio"
	"fmt"
	"hash/fnv"
	"os"
	"regexp"
	"strings"
)

// A question a journey asks before it runs.
type Question struct {
	Name    string   // its answer is $Name in the steps; a secret's name may hold a *
	Text    string   // what is asked
	How     string   // input, choose, filter, secret or password
	Options []string // choose: the choices
	Cmd     string   // filter: the command whose lines are the list; secret: `each` command
}

// Secret: a secret or password question. Its answers are never written to disk.
func (q Question) Secret() bool { return q.How == "secret" || q.How == "password" }

// A step: one shell line, or a note, or something you do yourself.
type Step struct {
	Title string
	Cmd   string
	Kind  string // run, sudo (as root, at your terminal), tty (at your terminal), note, you
}

type Journey struct {
	Name, Desc, Section string
	Questions           []Question
	Steps               []Step
	Once                bool   // forget the answers when done
	Confirm             string // what to type before it runs (a machine's name)
	Wipe                bool   // it erases a disk (else it replaces a machine's system)
	body                strings.Builder
}

// ID: changes with the journey's text, so progress through an older journey is not reused.
func (j *Journey) ID() string {
	h := fnv.New32a()
	h.Write([]byte(j.body.String()))
	return fmt.Sprintf("%08x", h.Sum32())
}

func (j *Journey) Question(name string) (Question, bool) {
	for _, q := range j.Questions {
		if q.Name == name {
			return q, true
		}
	}
	return Question{}, false
}

// Plain: the questions whose answers are kept (not secrets).
func (j *Journey) Plain() []Question {
	var qs []Question
	for _, q := range j.Questions {
		if !q.Secret() {
			qs = append(qs, q)
		}
	}
	return qs
}

func parseJourneys(path string) ([]*Journey, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	var js []*Journey
	var j *Journey
	section := ""
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 1<<20), 1<<20)
	n := 0
	for sc.Scan() {
		n++
		line := sc.Text()
		trimmed := strings.TrimSpace(line)
		switch {
		case strings.HasPrefix(line, "### "):
			section = strings.TrimSpace(line[4:])
			continue
		case strings.HasPrefix(line, "## "):
			name, desc, _ := strings.Cut(line[3:], "|")
			j = &Journey{Name: strings.TrimSpace(name), Desc: strings.TrimSpace(desc), Section: section}
			js = append(js, j)
			continue
		case trimmed == "" || strings.HasPrefix(trimmed, "#"):
			continue
		case j == nil:
			return nil, fmt.Errorf("%s:%d: a line before the first journey", path, n)
		}
		j.body.WriteString(line + "\n")
		switch {
		case strings.HasPrefix(line, "? "):
			parts := strings.SplitN(line[2:], "|", 3)
			if len(parts) < 2 {
				return nil, fmt.Errorf("%s:%d: a question needs a name and a text", path, n)
			}
			q := Question{Name: strings.ReplaceAll(parts[0], " ", ""), Text: strings.TrimSpace(parts[1]), How: "input"}
			if len(parts) == 3 {
				how := strings.TrimSpace(parts[2])
				word, rest, _ := strings.Cut(how, " ")
				switch word {
				case "choose":
					q.How, q.Options = "choose", strings.Fields(rest)
				case "filter":
					q.How, q.Cmd = "filter", strings.TrimSpace(rest)
				case "secret", "password":
					q.How = word
					if each, ok := strings.CutPrefix(strings.TrimSpace(rest), "each "); ok {
						q.Cmd = strings.TrimSpace(each)
					}
				case "":
				default:
					return nil, fmt.Errorf("%s:%d: unknown question kind %q", path, n, word)
				}
			}
			j.Questions = append(j.Questions, q)
		case strings.HasPrefix(line, "! "):
			word, rest, _ := strings.Cut(strings.TrimSpace(line[2:]), " ")
			switch word {
			case "once":
				j.Once = true
			case "wipe", "confirm":
				j.Confirm, j.Wipe = strings.TrimSpace(rest), word == "wipe"
			default:
				return nil, fmt.Errorf("%s:%d: unknown directive %q", path, n, word)
			}
		default:
			title, cmd, ok := strings.Cut(line, " | ")
			if !ok {
				return nil, fmt.Errorf("%s:%d: a step is <title> | <command>", path, n)
			}
			s := Step{Title: strings.TrimSpace(title), Cmd: strings.TrimSpace(cmd), Kind: "run"}
			for _, k := range []string{"note", "you", "tty"} {
				if c, ok := strings.CutPrefix(s.Cmd, k+": "); ok {
					s.Kind, s.Cmd = k, strings.TrimSpace(c)
				}
			}
			if c, ok := strings.CutPrefix(s.Cmd, "sudo "); ok {
				s.Kind, s.Cmd = "sudo", c
			}
			j.Steps = append(j.Steps, s)
		}
	}
	return js, sc.Err()
}

var varRef = regexp.MustCompile(`\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?`)

// expand: a title or note with $name (or ${name}) replaced by its answer.
func expand(s string, answers map[string]string) string {
	return varRef.ReplaceAllStringFunc(s, func(m string) string {
		name := varRef.FindStringSubmatch(m)[1]
		if v, ok := answers[name]; ok {
			return v
		}
		return m
	})
}
