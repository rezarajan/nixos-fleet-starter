package main

// What there is to know about the machine in maintenance mode: for the dashboard on its screen,
// and as JSON for `fleet machines` and `fleet install`.

import (
	"encoding/json"
	"net"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
	"time"
)

type Machine struct {
	Hostname string   `json:"hostname"`
	For      string   `json:"for,omitempty"` // the machine this image was made for; none: for any
	Install  State    `json:"install"`
	Running  bool     `json:"running"` // the install is being carried out
	Paths    int      `json:"paths,omitempty"`
	PathsAll int      `json:"pathsAll,omitempty"`
	Bytes    int64    `json:"bytes,omitempty"`
	BytesAll int64    `json:"bytesAll,omitempty"`
	Hardware Hardware `json:"hardware"`
	Links    []Link   `json:"links"`
	Gateway  string   `json:"gateway,omitempty"`
	DNS      []string `json:"dns,omitempty"`
	Tailnet  Tailnet  `json:"tailnet"`
	Tailcat  Tailcat  `json:"tailcat"`
	Boot     string   `json:"boot"` // uefi or bios
	Image    Image    `json:"image"`
	Uptime   int64    `json:"uptimeSeconds"`
}

type Hardware struct {
	Model  string `json:"model"`
	Serial string `json:"serial,omitempty"`
	CPU    string `json:"cpu"`
	Cores  int    `json:"cores"`
	Memory int64  `json:"memory"`
	Arch   string `json:"arch"`
	Disks  []Disk `json:"disks"`
}

type Disk struct {
	Name  string `json:"name"`
	Model string `json:"model"`
	Size  int64  `json:"size"`
	Bus   string `json:"bus,omitempty"`
}

type Link struct {
	Name      string   `json:"name"`
	MAC       string   `json:"mac"`
	Up        bool     `json:"up"` // plugged in, or joined to a Wi-Fi network
	Addresses []string `json:"addresses"`
}

type Tailnet struct {
	State string   `json:"state"` // Tailscale's own word for it, or "" when it is off
	ID    string   `json:"id,omitempty"`
	Name  string   `json:"name,omitempty"`
	IPs   []string `json:"ips,omitempty"`
	Seen  bool     `json:"online"`
	Why   string   `json:"why,omitempty"` // Tailscale's own complaint, when it has one
}

type Tailcat struct {
	On      bool   `json:"on"`
	Address string `json:"address,omitempty"`
}

func read(path string) string {
	b, _ := os.ReadFile(path)
	return strings.TrimSpace(string(b))
}

// hardware does not change while the machine is on (but a stick may be plugged in: disks do).
var fixed *Hardware

func hardware() Hardware {
	if fixed == nil {
		h := Hardware{Arch: uname()}
		for _, f := range []string{"sys_vendor", "product_name"} {
			if s := read("/sys/class/dmi/id/" + f); s != "" && plausibleID(s) {
				h.Model = strings.TrimSpace(h.Model + " " + s)
			}
		}
		h.Model = or(h.Model, strings.Trim(read("/proc/device-tree/model"), "\x00"))
		h.Model = or(h.Model, "unknown model")
		if s := read("/sys/class/dmi/id/product_serial"); plausibleID(s) {
			h.Serial = s
		}
		for _, l := range strings.Split(read("/proc/cpuinfo"), "\n") {
			k, v, _ := strings.Cut(l, ":")
			switch strings.TrimSpace(k) {
			case "processor":
				h.Cores++
			case "model name":
				h.CPU = strings.TrimSpace(v)
			}
		}
		h.CPU = or(h.CPU, h.Arch)
		var si syscall.Sysinfo_t
		if syscall.Sysinfo(&si) == nil {
			h.Memory = int64(si.Totalram) * int64(si.Unit)
		}
		fixed = &h
	}
	h := *fixed
	h.Disks = []Disk{}
	for _, d := range blockDevices() {
		image := false
		walk([]blockDevice{d}, func(x blockDevice) { image = image || x.Label == imageLabel })
		if d.Type == "disk" && d.Size > 0 && !image && !strings.HasPrefix(d.Name, "/dev/zram") && !strings.HasPrefix(d.Name, "/dev/fd") {
			h.Disks = append(h.Disks, Disk{d.Name, strings.TrimSpace(d.Model), d.Size, d.Tran})
		}
	}
	return h
}

func uname() string {
	var u syscall.Utsname
	_ = syscall.Uname(&u)
	var b strings.Builder
	for _, c := range u.Machine {
		if c == 0 {
			break
		}
		b.WriteByte(byte(c))
	}
	return b.String()
}

func links() []Link {
	out := []Link{}
	list, _ := net.Interfaces()
	for _, l := range list {
		// Cards, not the tunnels: those are told of by themselves.
		if !exists("/sys/class/net/" + l.Name + "/device") {
			continue
		}
		x := Link{Name: l.Name, MAC: l.HardwareAddr.String(), Up: read("/sys/class/net/"+l.Name+"/carrier") == "1", Addresses: []string{}}
		addrs, _ := l.Addrs()
		for _, a := range addrs {
			if ip, ok := a.(*net.IPNet); ok && !ip.IP.IsLinkLocalUnicast() {
				x.Addresses = append(x.Addresses, a.String())
			}
		}
		out = append(out, x)
	}
	return out
}

func gateway() string {
	rs, _ := routesAll()
	best, metric := "", uint32(1<<32-1)
	for _, r := range rs {
		if !r.dst.IsValid() && !r.v6 && r.gateway.IsValid() && r.metric < metric {
			best, metric = r.gateway.String(), r.metric
		}
	}
	return best
}

func tailnetStatus() Tailnet {
	out, err := exec.Command("timeout", "5", "tailscale", "status", "--json", "--peers=false").Output()
	if err != nil && len(out) == 0 {
		return Tailnet{}
	}
	var v struct {
		BackendState string
		Health       []string
		Self         struct {
			ID           string
			DNSName      string
			HostName     string
			Online       bool
			TailscaleIPs []string
		}
	}
	if json.Unmarshal(out, &v) != nil {
		return Tailnet{}
	}
	t := Tailnet{State: v.BackendState, ID: v.Self.ID, IPs: v.Self.TailscaleIPs, Seen: v.Self.Online}
	t.Name, _, _ = strings.Cut(v.Self.DNSName, ".")
	t.Name = or(t.Name, v.Self.HostName)
	if len(v.Health) > 0 && !(t.State == "Running" && t.Seen) {
		t.Why = v.Health[0]
	}
	return t
}

func tailcatStatus() Tailcat {
	a := carried("tailcat/address")
	if a == "" {
		return Tailcat{}
	}
	return Tailcat{Address: a, On: exec.Command("systemctl", "-q", "is-active", "fleet-tailcat-provision.service").Run() == nil}
}

// Image: the schematic it was composed from (installer/default.nix).
type Image struct {
	ID           string   `json:"id"`
	Extensions   []string `json:"extensions"`
	KernelParams []string `json:"kernelParams"`
}

func look() Machine {
	m := Machine{
		For: carried("hostname"), Install: readState(), Running: active(), Hardware: hardware(), Links: links(),
		Gateway: gateway(), DNS: nameservers(read("/run/systemd/resolve/resolv.conf")),
		Tailnet: tailnetStatus(), Tailcat: tailcatStatus(), Boot: "bios",
	}
	_ = json.Unmarshal([]byte(read("/etc/fleet-schematic.json")), &m.Image)
	m.Hostname, _ = os.Hostname()
	if exists("/sys/firmware/efi") {
		m.Boot = "uefi"
	}
	up, _, _ := strings.Cut(read("/proc/uptime"), ".")
	m.Uptime, _ = strconv.ParseInt(up, 10, 64)
	if n := stageNumber(m.Install.Stage); n > 0 {
		if p, err := readPlan(); err == nil {
			m.PathsAll = len(p.Closure)
			m.Paths, m.Bytes, m.BytesAll = have(p)
		}
	}
	return m
}

// looker: look, at most every so often for what costs most, so that a dashboard is no load.
type looker struct {
	m    Machine
	slow time.Time
}

func (l *looker) next() Machine {
	if time.Since(l.slow) > 5*time.Second {
		l.m, l.slow = look(), time.Now()
		return l.m
	}
	l.m.Install, l.m.Links = readState(), links()
	return l.m
}
