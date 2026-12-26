// fleet-maintenance: the one program of maintenance mode (installer/base.nix), the system a
// machine runs in memory until its own is installed. Only Go's standard library, and static, so
// that it also runs on whatever system a machine has before it is switched over.
//
// On that earlier system:
//
//	save-network DIR   its addresses and routes, as networkd units
//	pack DIR           a folder as an initrd (cpio, gzip), to standard output
//
// As /init, the first program the kernel starts, it puts maintenance mode together (init.go). In it:
//
//	identity           at boot: takes the machine's name, and notices an image that has done its work
//	dashboard          what the machine is, how it is reached and what is happening, on a terminal
//	console            the same as plain lines, on the serial ports
//	status             the same as JSON
//	begin              takes a plan (install.go) on standard input and starts it, unless it already is
//	run                carries the plan out (fleet-install.service)
//	follow OFFSET HOST  the install's output from there on, until it needs something or ends
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strconv"
)

func main() {
	if os.Getpid() == 1 && os.Args[0] == "/init" {
		initMain()
	}
	args := os.Args[1:]
	if len(args) == 0 {
		fail("usage: fleet-maintenance <command>")
	}
	arg := func(i int) string {
		if len(args) <= i {
			fail("fleet-maintenance %s: an argument is missing", args[0])
		}
		return args[i]
	}
	var err error
	switch args[0] {
	case "save-network":
		err = saveNetwork(arg(1))
	case "pack":
		err = pack(os.Stdout, arg(1))
	case "identity":
		err = identity()
	case "dashboard":
		err = dashboard()
	case "console":
		err = console()
	case "status":
		enc := json.NewEncoder(os.Stdout)
		enc.SetIndent("", "  ")
		err = enc.Encode(look())
	case "begin":
		err = begin(os.Stdin)
	case "run":
		err = run()
	case "follow":
		offset, e := strconv.ParseInt(arg(1), 10, 64)
		if e != nil {
			fail("follow: %v", e)
		}
		os.Exit(follow(os.Stdout, offset, arg(2)))
	default:
		fail("fleet-maintenance: unknown command %s", args[0])
	}
	if err != nil {
		fail("fleet-maintenance: %v", err)
	}
}

func fail(format string, a ...any) {
	fmt.Fprintf(os.Stderr, format+"\n", a...)
	os.Exit(1)
}
