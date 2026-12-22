package main

// The look: one palette, for dark and light terminals, used by every screen and by the forms.

import (
	"image/color"
	"strings"

	"charm.land/huh/v2"
	"charm.land/lipgloss/v2"
)

type Palette struct {
	Accent, Accent2, Ok, Warn, Err, Info, Text, Muted, Faint, Line, Panel, OnAccent color.Color
}

func palette(dark bool) Palette {
	ld := lipgloss.LightDark(dark)
	return Palette{
		Accent:   ld(lipgloss.Color("#6D28D9"), lipgloss.Color("#A78BFA")),
		Accent2:  ld(lipgloss.Color("#DB2777"), lipgloss.Color("#F472B6")),
		Ok:       ld(lipgloss.Color("#047857"), lipgloss.Color("#34D399")),
		Warn:     ld(lipgloss.Color("#B45309"), lipgloss.Color("#FBBF24")),
		Err:      ld(lipgloss.Color("#B91C1C"), lipgloss.Color("#F87171")),
		Info:     ld(lipgloss.Color("#1D4ED8"), lipgloss.Color("#60A5FA")),
		Text:     ld(lipgloss.Color("#1F2937"), lipgloss.Color("#E5E7EB")),
		Muted:    ld(lipgloss.Color("#6B7280"), lipgloss.Color("#9CA3AF")),
		Faint:    ld(lipgloss.Color("#9CA3AF"), lipgloss.Color("#4B5563")),
		Line:     ld(lipgloss.Color("#D1D5DB"), lipgloss.Color("#374151")),
		Panel:    ld(lipgloss.Color("#F5F3FF"), lipgloss.Color("#17131F")),
		OnAccent: ld(lipgloss.Color("#FFFFFF"), lipgloss.Color("#0B0712")),
	}
}

type Styles struct {
	P                                  Palette
	Title, Heading, Text, Muted, Faint lipgloss.Style
	Ok, Warn, Err, Info, Accent        lipgloss.Style
	Panel, PanelFocused, Card, Key     lipgloss.Style
	Badge                              func(text string, fg color.Color) string
	Chip                               func(text string, bg color.Color) string
}

func newStyles(dark bool) Styles {
	p := palette(dark)
	fg := func(c color.Color) lipgloss.Style { return lipgloss.NewStyle().Foreground(c) }
	s := Styles{
		P:       p,
		Title:   fg(p.Accent).Bold(true),
		Heading: fg(p.Accent2).Bold(true),
		Text:    fg(p.Text),
		Muted:   fg(p.Muted),
		Faint:   fg(p.Faint),
		Ok:      fg(p.Ok),
		Warn:    fg(p.Warn),
		Err:     fg(p.Err),
		Info:    fg(p.Info),
		Accent:  fg(p.Accent),
		Panel: lipgloss.NewStyle().Border(lipgloss.RoundedBorder()).BorderForeground(p.Line).
			Padding(0, 1),
		PanelFocused: lipgloss.NewStyle().Border(lipgloss.RoundedBorder()).BorderForeground(p.Accent).
			Padding(0, 1),
		Card: lipgloss.NewStyle().Border(lipgloss.RoundedBorder()).BorderForeground(p.Line).Padding(0, 1),
		Key:  fg(p.Accent).Bold(true),
	}
	s.Badge = func(text string, c color.Color) string {
		return lipgloss.NewStyle().Foreground(c).Render("●") + " " + fg(p.Muted).Render(text)
	}
	s.Chip = func(text string, bg color.Color) string {
		return lipgloss.NewStyle().Background(bg).Foreground(p.OnAccent).Bold(true).Padding(0, 1).Render(text)
	}
	return s
}

// gradient: text coloured from one colour to another, letter by letter.
func gradient(text string, from, to color.Color) string {
	r := []rune(text)
	if len(r) == 0 {
		return ""
	}
	cs := lipgloss.Blend1D(max(len(r), 2), from, to)
	var b strings.Builder
	for i, c := range r {
		b.WriteString(lipgloss.NewStyle().Foreground(cs[i]).Bold(true).Render(string(c)))
	}
	return b.String()
}

// formTheme: huh's forms in the same palette.
func formTheme(dark bool) huh.Theme {
	return huh.ThemeFunc(func(bool) *huh.Styles {
		p := palette(dark)
		t := huh.ThemeBase(dark)
		t.Focused.Base = t.Focused.Base.BorderForeground(p.Accent)
		t.Focused.Card = t.Focused.Base
		t.Focused.Title = t.Focused.Title.Foreground(p.Accent).Bold(true)
		t.Focused.NoteTitle = t.Focused.NoteTitle.Foreground(p.Accent).Bold(true).MarginBottom(1)
		t.Focused.Description = t.Focused.Description.Foreground(p.Muted)
		t.Focused.ErrorIndicator = t.Focused.ErrorIndicator.Foreground(p.Err)
		t.Focused.ErrorMessage = t.Focused.ErrorMessage.Foreground(p.Err)
		t.Focused.SelectSelector = t.Focused.SelectSelector.Foreground(p.Accent2)
		t.Focused.NextIndicator = t.Focused.NextIndicator.Foreground(p.Accent2)
		t.Focused.PrevIndicator = t.Focused.PrevIndicator.Foreground(p.Accent2)
		t.Focused.Option = t.Focused.Option.Foreground(p.Text)
		t.Focused.SelectedOption = t.Focused.SelectedOption.Foreground(p.Ok)
		t.Focused.SelectedPrefix = lipgloss.NewStyle().Foreground(p.Ok).SetString("✓ ")
		t.Focused.UnselectedPrefix = lipgloss.NewStyle().Foreground(p.Faint).SetString("• ")
		t.Focused.UnselectedOption = t.Focused.UnselectedOption.Foreground(p.Text)
		t.Focused.FocusedButton = t.Focused.FocusedButton.Foreground(p.OnAccent).Background(p.Accent)
		t.Focused.Next = t.Focused.FocusedButton
		t.Focused.BlurredButton = t.Focused.BlurredButton.Foreground(p.Text).Background(p.Line)
		t.Focused.TextInput.Cursor = t.Focused.TextInput.Cursor.Foreground(p.Accent2)
		t.Focused.TextInput.Placeholder = t.Focused.TextInput.Placeholder.Foreground(p.Faint)
		t.Focused.TextInput.Prompt = t.Focused.TextInput.Prompt.Foreground(p.Accent2)
		t.Blurred = t.Focused
		t.Blurred.Base = t.Focused.Base.BorderStyle(lipgloss.HiddenBorder())
		t.Blurred.Card = t.Blurred.Base
		t.Blurred.Title = t.Blurred.Title.Foreground(p.Muted).Bold(false)
		t.Blurred.NextIndicator = lipgloss.NewStyle()
		t.Blurred.PrevIndicator = lipgloss.NewStyle()
		t.Group.Title = t.Focused.Title
		t.Group.Description = t.Focused.Description
		return t
	})
}
