package main

// The dashboard: what a person standing at the machine needs to know, and nothing to log in to.
// Drawn with plain ANSI codes, for the Linux console, a serial terminal or `fleet dashboard`.

import (
	"bufio"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode/utf8"
	"unsafe"
)

const (
	bold   = "\x1b[1m"
	dim    = "\x1b[2m"
	red    = "\x1b[31m"
	green  = "\x1b[32m"
	yellow = "\x1b[33m"
	cyan   = "\x1b[36m"
	plain  = "\x1b[0m"
)

func terminal() (w, h int) {
	var s struct{ rows, cols, x, y uint16 }
	_, _, e := syscall.Syscall(syscall.SYS_IOCTL, os.Stdout.Fd(), syscall.TIOCGWINSZ, uintptr(unsafe.Pointer(&s)))
	if e != 0 || s.cols == 0 || s.rows == 0 {
		return 80, 24
	}
	return int(s.cols), int(s.rows)
}

// tail: the last lines of what is going on: the install's log if there is one, else the
// journal of what brings the machine onto the network.
type tail struct {
	mu    sync.Mutex
	lines []string
	log   bool
}

func (t *tail) add(l string) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.lines = append(t.lines, clean(l)); len(t.lines) > 400 {
		t.lines = t.lines[len(t.lines)-300:]
	}
}

func (t *tail) last(n int) []string {
	t.mu.Lock()
	defer t.mu.Unlock()
	return append([]string{}, t.lines[max(0, len(t.lines)-n):]...)
}

func (t *tail) journal() {
	c := exec.Command("journalctl", "-f", "-n", "50", "-o", "cat", "-u", "fleet-*", "-u", "systemd-networkd", "-u", "iwd",
		"-u", "tailscaled-autoconnect", "-u", "sshd")
	c.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGTERM}
	out, err := c.StdoutPipe()
	if err != nil || c.Start() != nil {
		return
	}
	for s := bufio.NewScanner(out); s.Scan(); {
		t.mu.Lock()
		skip := t.log
		t.mu.Unlock()
		if !skip {
			t.add(s.Text())
		}
	}
	_ = c.Wait()
}

func (t *tail) install() {
	var offset int64
	for {
		if f, err := os.Open(file("log")); err == nil {
			t.mu.Lock()
			if !t.log {
				t.log, t.lines = true, nil
			}
			t.mu.Unlock()
			_, _ = f.Seek(offset, io.SeekStart)
			r := bufio.NewReader(f)
			for {
				l, err := r.ReadString('\n')
				if err != nil {
					break // half a line: again next time
				}
				offset += int64(len(l))
				t.add(strings.TrimRight(l, "\r\n"))
			}
			f.Close()
		}
		time.Sleep(500 * time.Millisecond)
	}
}

// clean: a line of someone else's output, without what would move the cursor or change colours.
func clean(l string) string {
	var b strings.Builder
	esc := false
	if i := strings.LastIndexByte(l, '\r'); i >= 0 {
		l = l[i+1:]
	}
	for _, r := range l {
		switch {
		case r == 0x1b:
			esc = true
		case esc:
			esc = !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z')
		case r == '\t':
			b.WriteString("  ")
		case r >= ' ' && r != 0x7f && r != utf8.RuneError:
			b.WriteRune(r)
		}
	}
	return b.String()
}

func dashboard() error {
	quit := make(chan os.Signal, 1)
	signal.Notify(quit, syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
	fmt.Print("\x1b[?25l\x1b[2J")
	defer fmt.Print("\x1b[?25h\x1b[0m\n")
	t := &tail{}
	go t.journal()
	go t.install()
	l := &looker{}
	for {
		w, h := terminal()
		// Each line is cleared as it is written, not the screen: no flicker.
		if _, err := fmt.Print("\x1b[H" + strings.Join(screen(l.next(), t.last(h), w, h), "\x1b[K\r\n") + "\x1b[K\x1b[J"); err != nil {
			return nil
		}
		select {
		case <-quit:
			return nil
		case <-time.After(time.Second):
		}
	}
}

// fit: a line of at most w characters, colours not counted.
func fit(s string, w int) string {
	var b strings.Builder
	n, esc := 0, false
	for _, r := range s {
		switch {
		case r == 0x1b:
			esc = true
		case esc:
			esc = r != 'm'
		default:
			if n++; n > w {
				b.WriteString(plain)
				return b.String()
			}
		}
		b.WriteRune(r)
	}
	return b.String()
}

func screen(m Machine, log []string, w, h int) []string {
	stage, colour, hint := headline(m)
	up := time.Duration(m.Uptime) * time.Second
	out := []string{
		" " + bold + cyan + "FLEET" + plain + "  " + bold + m.Hostname + plain + dim + "   " + m.Hardware.Model + "   up " + up.String() + plain,
		" " + strings.Repeat("─", max(w-2, 0)),
		" " + colour + bold + stage + plain,
	}
	for _, l := range hint {
		out = append(out, " "+l)
	}
	out = append(out, "")
	row := func(k, v string) { out = append(out, fmt.Sprintf(" %s%-10s%s%s", dim, k, plain, v)) }
	for _, l := range networkRows(m) {
		row(l[0], l[1])
	}
	hw := m.Hardware
	if m.Image.ID != "" {
		row("Image", strings.TrimSpace(m.Image.ID+"  "+strings.Join(append(m.Image.Extensions, m.Image.KernelParams...), " ")))
	}
	row("Hardware", fmt.Sprintf("%s (%d), %s memory, %s", hw.CPU, hw.Cores, size(hw.Memory), strings.ToUpper(m.Boot)))
	for i, d := range hw.Disks {
		k := ""
		if i == 0 {
			k = "Disks"
		}
		if i == 4 && len(hw.Disks) > 5 {
			row(k, fmt.Sprintf("and %d more", len(hw.Disks)-i))
			break
		}
		row(k, strings.TrimSpace(fmt.Sprintf("%s  %s  %s", d.Name, size(d.Size), d.Model)))
	}
	out = append(out, " "+dim+strings.Repeat("─", max(w-2, 0))+plain)
	if room := h - len(out); room > 0 {
		for _, l := range log[max(0, len(log)-room):] {
			switch {
			case strings.HasPrefix(l, "==> "):
				l = bold + cyan + l + plain
			case strings.HasPrefix(l, "    ✓"):
				l = green + l + plain
			case strings.HasPrefix(l, "    !"):
				l = red + l + plain
			}
			out = append(out, " "+l)
		}
	}
	if len(out) > h {
		out = out[:h]
	}
	for i := range out {
		out[i] = fit(out[i], w)
	}
	return out
}

// headline: what is going on, in one line, and what to do about it.
func headline(m Machine) (stage, colour string, hint []string) {
	s := m.Install
	n := stageNumber(s.Stage)
	cmd := "fleet install <machine> --via tailscale:" + or(m.Tailnet.Name, m.Hostname)
	if m.For != "" {
		cmd = "fleet install " + m.For
	}
	switch {
	case s.Stage == spent && s.Starting:
		return s.Host + " IS INSTALLED ALREADY", yellow, []string{
			"This machine started its installation image again. Its own disk is started in some seconds.",
			"To install it again: a new image (fleet image), or \"Install again\" in this one's boot menu.",
		}
	case s.Stage == spent:
		return s.Host + " IS INSTALLED ALREADY", yellow, []string{
			"This machine started its installation image again. Nothing was changed.",
			"Take the image out (or put the disk first in the boot order) and restart.",
			"To install it again: a new image (fleet image), or \"Install again\" in this one's boot menu.",
		}
	case n == 0:
		return "MAINTENANCE MODE", green, []string{
			"This system runs in memory: nothing on the disks was changed.",
			"To install it, on your computer:  " + bold + cmd + plain,
		}
	case s.Failed:
		return fmt.Sprintf("INSTALLING %s STOPPED (%d/%d %s)", s.Host, n, len(stages), s.Stage), red, []string{
			s.Error,
			"To go on from there, on your computer:  " + bold + "fleet install " + s.Host + plain,
		}
	}
	stage = fmt.Sprintf("INSTALLING %s   %d/%d %s", s.Host, n, len(stages), s.Stage)
	if m.BytesAll > 0 && (s.Stage == fetch || s.Stage == copying) {
		hint = append(hint, fmt.Sprintf("%s  %d of %d paths, %s of %s", bar(m.Bytes, m.BytesAll, 30), m.Paths, m.PathsAll, size(m.Bytes), size(m.BytesAll)))
	}
	switch {
	case s.Stage == copying:
		hint = append(hint, "The computer that runs fleet is sending the rest. If it stopped: fleet install "+s.Host+" again.")
	case n > stageNumber(copying):
		hint = append(hint, "It finishes by itself, and restarts into "+s.Host+".")
	default:
		hint = append(hint, "It goes on by itself, also when the computer that runs fleet is away.")
	}
	return stage, cyan, hint
}

func bar(n, of int64, w int) string {
	full := int(n * int64(w) / of)
	return "[" + strings.Repeat("#", full) + strings.Repeat(".", w-full) + "]"
}

func networkRows(m Machine) (rows [][2]string) {
	key := func(k string) string {
		if len(rows) > 0 && k == "Network" {
			return ""
		}
		return k
	}
	for _, l := range m.Links {
		v := l.Name + "  "
		switch {
		case len(l.Addresses) > 0:
			v += strings.Join(l.Addresses, "  ")
		case l.Up:
			v += yellow + "connected, waiting for an address" + plain
		default:
			v += dim + "not connected" + plain
		}
		rows = append(rows, [2]string{key("Network"), v})
	}
	if len(m.Links) == 0 {
		rows = append(rows, [2]string{"Network", red + "no network card that this image has a driver for" + plain})
	}
	if m.Gateway != "" {
		rows = append(rows, [2]string{"Gateway", m.Gateway + "   DNS " + or(strings.Join(m.DNS, " "), "none")})
	}
	t := m.Tailnet
	switch {
	case t.State == "Running" && t.Seen:
		rows = append(rows, [2]string{"Tailnet", green + "online" + plain + "  " + t.Name + "  " + strings.Join(t.IPs, "  ")})
	case t.State == "":
		rows = append(rows, [2]string{"Tailnet", dim + "off" + plain})
	case t.State == "NeedsLogin" || t.State == "NoState":
		rows = append(rows, [2]string{"Tailnet", yellow + "not joined" + plain + "  " + t.Why})
	default:
		rows = append(rows, [2]string{"Tailnet", yellow + strings.ToLower(t.State) + plain + "  " + t.Name + "  " + t.Why})
	}
	if m.Tailcat.Address != "" {
		on := yellow + "starting" + plain
		if m.Tailcat.On {
			on = green + "serving" + plain
		}
		rows = append(rows, [2]string{"Tailcat", on + "  " + m.Tailcat.Address})
	}
	return rows
}

// console: on the serial ports, where a screen would only scroll by: a line whenever something
// that matters changes, and the install's log.
func console() error {
	var ports []io.Writer
	for _, name := range strings.Fields(read("/sys/class/tty/console/active")) {
		if strings.HasPrefix(name, "tty") && len(name) > 3 && name[3] >= '0' && name[3] <= '9' {
			continue // the screen: the dashboard is there
		}
		// Not every port that has a name has a chip behind it: then writing fails, or waits for ever.
		if f, err := os.OpenFile("/dev/"+name, os.O_WRONLY|syscall.O_NOCTTY|syscall.O_NONBLOCK, 0); err == nil {
			ports = append(ports, f)
		}
	}
	out := io.Writer(writers(ports))
	go func() {
		for offset := int64(0); ; time.Sleep(time.Second) {
			if f, err := os.Open(file("log")); err == nil {
				_, _ = f.Seek(offset, io.SeekStart)
				b, _ := io.ReadAll(f)
				f.Close()
				offset += int64(len(b))
				_, _ = out.Write([]byte(strings.ReplaceAll(string(b), "\n", "\r\n")))
			}
		}
	}()
	said := ""
	for ; ; time.Sleep(3 * time.Second) {
		m := look()
		stage, _, hint := headline(m)
		lines := []string{"", "fleet: " + m.Hostname + ": " + stage}
		if stageNumber(m.Install.Stage) > 0 && !m.Install.Failed {
			continue // the log says it all
		}
		for _, h := range hint {
			lines = append(lines, "  "+h)
		}
		for _, r := range networkRows(m) {
			lines = append(lines, fmt.Sprintf("  %-10s%s", r[0], r[1]))
		}
		for i := range lines {
			lines[i] = clean(lines[i])
		}
		if now := strings.Join(lines, "\r\n") + "\r\n"; now != said {
			said = now
			_, _ = out.Write([]byte(now))
		}
	}
}

// writers: all of them, whatever happens to one.
type writers []io.Writer

func (ws writers) Write(b []byte) (int, error) {
	for _, w := range ws {
		_, _ = w.Write(b)
	}
	return len(b), nil
}
