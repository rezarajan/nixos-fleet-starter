package main

// The network a machine has before it is switched to maintenance mode, written as networkd units,
// so that it has the same one after. DHCP stays on too: it is asked for the same address again.

import (
	"encoding/binary"
	"fmt"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
)

var (
	tailscaleNet4 = netip.MustParsePrefix("100.64.0.0/10")
	tailscaleNet6 = netip.MustParsePrefix("fd7a:115c:a1e0::/48")
)

type address struct {
	link   int
	prefix netip.Prefix
	static bool
	global bool
}

type route struct {
	link    int
	dst     netip.Prefix // invalid: the default route
	v6      bool
	gateway netip.Addr
	onlink  bool
	metric  uint32
	from    byte // who set it (RTPROT_*)
}

func saveNetwork(dir string) error {
	links, err := net.Interfaces()
	if err != nil {
		return err
	}
	card := func(l net.Interface) bool { return exists("/sys/class/net/" + l.Name + "/device") }
	addrs, err := addresses()
	if err != nil {
		return err
	}
	routes, err := routes()
	if err != nil {
		return err
	}
	var dns []string
	for _, f := range []string{"/run/systemd/resolve/resolv.conf", "/etc/resolv.conf"} {
		if b, err := os.ReadFile(f); err == nil {
			dns = nameservers(string(b))
			break
		}
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	for name, unit := range networkUnits(links, card, addrs, routes, dns) {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(unit), 0o644); err != nil {
			return err
		}
	}
	return nil
}

// networkUnits: one unit for each hardware address. A bridge or bond has the address of the card
// under it, and maintenance mode only makes the card: it takes over what they all had. Those with
// no card under them (containers' and virtual machines' own networks) are left behind.
func networkUnits(links []net.Interface, card func(net.Interface) bool, addrs []address, routes []route, dns []string) map[string]string {
	units := map[string]string{}
	byMAC, real := map[string][]int{}, map[string]bool{}
	for _, l := range links {
		if l.Flags&net.FlagLoopback == 0 && len(l.HardwareAddr) == 6 {
			byMAC[l.HardwareAddr.String()] = append(byMAC[l.HardwareAddr.String()], l.Index)
			real[l.HardwareAddr.String()] = real[l.HardwareAddr.String()] || card(l)
		}
	}
	for mac, idx := range byMAC {
		if !real[mac] {
			continue
		}
		on := func(link int) bool {
			for _, i := range idx {
				if i == link {
					return true
				}
			}
			return false
		}
		var static, network, routing []string
		var lease string
		for _, a := range addrs {
			switch {
			case !on(a.link) || !a.global:
			case a.static:
				static = append(static, "Address="+a.prefix.String())
			case a.prefix.Addr().Is4() && lease == "":
				lease = a.prefix.Addr().String()
			}
		}
		if len(static) == 0 && lease == "" {
			continue // nothing to keep: the defaults ask DHCP
		}
		for _, r := range routes {
			if !on(r.link) {
				continue
			}
			routing = append(routing, "", "[Route]")
			switch {
			case r.dst.IsValid():
				routing = append(routing, "Destination="+r.dst.String())
			case r.v6:
				routing = append(routing, "Destination=::/0")
			default:
				routing = append(routing, "Destination=0.0.0.0/0")
			}
			if r.gateway.IsValid() {
				routing = append(routing, "Gateway="+r.gateway.String())
			}
			if r.onlink {
				routing = append(routing, "GatewayOnLink=yes")
			}
			if r.metric != 0 {
				routing = append(routing, fmt.Sprintf("Metric=%d", r.metric))
			}
		}
		sort.Strings(static)
		network = append([]string{"DHCP=yes", "IPv6AcceptRA=yes", "LLDP=yes"}, static...)
		if len(static) > 0 {
			for _, d := range dns {
				network = append(network, "DNS="+d)
			}
		}
		// Kind: the card itself, not what it had on top.
		lines := append([]string{"[Match]", "MACAddress=" + mac, "Kind=!*", "", "[Network]"}, network...)
		lines = append(lines, routing...)
		if lease != "" {
			lines = append(lines, "", "[DHCPv4]", "RequestAddress="+lease)
		}
		units["10-"+strings.ReplaceAll(mac, ":", "")+".network"] = strings.Join(lines, "\n") + "\n"
	}
	return units
}

// nameservers: those of a resolv.conf that another system can use too.
func nameservers(conf string) []string {
	var out []string
	for _, l := range strings.Split(conf, "\n") {
		f := strings.Fields(l)
		if len(f) < 2 || f[0] != "nameserver" {
			continue
		}
		a, err := netip.ParseAddr(f[1])
		// Not a resolver on the machine itself, nor Tailscale's.
		if err == nil && !a.IsLoopback() && !tailscaleNet4.Contains(a) && !tailscaleNet6.Contains(a) {
			out = append(out, a.String())
		}
	}
	return out
}

func netlink(kind int, want uint16, each func(m syscall.NetlinkMessage, attrs map[uint16][]byte)) error {
	rib, err := syscall.NetlinkRIB(kind, syscall.AF_UNSPEC)
	if err != nil {
		return err
	}
	msgs, err := syscall.ParseNetlinkMessage(rib)
	if err != nil {
		return err
	}
	for i := range msgs {
		if msgs[i].Header.Type != want {
			continue
		}
		list, err := syscall.ParseNetlinkRouteAttr(&msgs[i])
		if err != nil {
			return err
		}
		attrs := map[uint16][]byte{}
		for _, a := range list {
			attrs[a.Attr.Type] = a.Value
		}
		each(msgs[i], attrs)
	}
	return nil
}

func addresses() ([]address, error) {
	const flags, permanent = 8, 0x80 // IFA_FLAGS, IFA_F_PERMANENT
	var out []address
	err := netlink(syscall.RTM_GETADDR, syscall.RTM_NEWADDR, func(m syscall.NetlinkMessage, a map[uint16][]byte) {
		raw := a[syscall.IFA_LOCAL]
		if raw == nil {
			raw = a[syscall.IFA_ADDRESS]
		}
		ip, ok := netip.AddrFromSlice(raw)
		if !ok || len(m.Data) < 8 {
			return
		}
		f := uint32(m.Data[2])
		if v := a[flags]; len(v) >= 4 {
			f = binary.NativeEndian.Uint32(v)
		}
		out = append(out, address{
			link:   int(binary.NativeEndian.Uint32(m.Data[4:8])),
			prefix: netip.PrefixFrom(ip, int(m.Data[1])),
			static: f&permanent != 0,
			global: m.Data[3] == syscall.RT_SCOPE_UNIVERSE,
		})
	})
	return out, err
}

// routes: those somebody set, and not the ones that come with an address, or from DHCP or a router.
func routes() ([]route, error) {
	const redirect, kernel, ra, dhcp = 1, 2, 9, 16 // RTPROT_*
	all, err := routesAll()
	var out []route
	for _, r := range all {
		if r.from != redirect && r.from != kernel && r.from != ra && r.from != dhcp {
			out = append(out, r)
		}
	}
	return out, err
}

func routesAll() ([]route, error) {
	const onlink = 4 // RTNH_F_ONLINK
	var out []route
	err := netlink(syscall.RTM_GETROUTE, syscall.RTM_NEWROUTE, func(m syscall.NetlinkMessage, a map[uint16][]byte) {
		if len(m.Data) < 12 || len(a[syscall.RTA_OIF]) < 4 {
			return
		}
		family, bits, table, proto, kind := m.Data[0], m.Data[1], m.Data[4], m.Data[5], m.Data[7]
		if table != syscall.RT_TABLE_MAIN || kind != syscall.RTN_UNICAST {
			return
		}
		r := route{
			link:   int(binary.NativeEndian.Uint32(a[syscall.RTA_OIF])),
			v6:     family == syscall.AF_INET6,
			from:   proto,
			onlink: binary.NativeEndian.Uint32(m.Data[8:12])&onlink != 0,
		}
		if ip, ok := netip.AddrFromSlice(a[syscall.RTA_DST]); ok && bits > 0 {
			r.dst = netip.PrefixFrom(ip, int(bits))
		}
		if ip, ok := netip.AddrFromSlice(a[syscall.RTA_GATEWAY]); ok {
			r.gateway = ip
		} else if via := a[18]; len(via) > 2 { // RTA_VIA: an IPv4 route through an IPv6 gateway
			if ip, ok := netip.AddrFromSlice(via[2:]); ok {
				r.gateway = ip
			}
		}
		if v := a[syscall.RTA_PRIORITY]; len(v) >= 4 && !r.v6 {
			r.metric = binary.NativeEndian.Uint32(v)
		}
		out = append(out, r)
	})
	return out, err
}
