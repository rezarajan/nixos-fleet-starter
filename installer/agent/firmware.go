package main

// The firmware's boot entries (UEFI), written as Linux shows them: one file for each variable. An
// image that stays first in the boot order would come up after every restart; so it tells the
// firmware to start the machine's own disk, for once ("BootNext"). The boot order stays the owner's.

import (
	"bytes"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
	"unicode/utf16"
)

var (
	efivars  = "/sys/firmware/efi/efivars"
	sysBlock = "/sys/class/block"
)

const (
	efiGlobal = "-8be4df61-93ca-11d2-aa0d-00e098032b8c"
	ourEntry  = "fleet: the installed system "
	// A disk that does not start brings the image back, each time. Then it stays, and says so.
	maxStarts  = 3
	startsKept = 2 * time.Hour // a server may take many minutes for each
)

func writeEFI(name string, value []byte) error {
	// Kept without power, and there for the boot loader and the system: 7.
	return os.WriteFile(filepath.Join(efivars, name+efiGlobal), append([]byte{7, 0, 0, 0}, value...), 0o644)
}

func utf16le(s string) []byte {
	var b bytes.Buffer
	_ = binary.Write(&b, binary.LittleEndian, append(utf16.Encode([]rune(s)), 0))
	return b.Bytes()
}

// guidBytes: a GUID as UEFI stores it: its first three parts little-endian.
func guidBytes(s string) ([]byte, error) {
	b, err := hex.DecodeString(strings.ReplaceAll(s, "-", ""))
	if err != nil || len(b) != 16 {
		return nil, fmt.Errorf("%q is not the ID of a GPT partition", s)
	}
	b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7] = b[3], b[2], b[1], b[0], b[5], b[4], b[7], b[6]
	return b, nil
}

type partition struct {
	number      uint32
	start, size uint64 // in the disk's own blocks
	guid        []byte
}

// loadOption: a boot entry: its title, and the file on that partition.
func loadOption(title string, p partition, file string) []byte {
	path := utf16le(`\` + strings.ReplaceAll(file, "/", `\`))
	var d, b bytes.Buffer
	put := func(w *bytes.Buffer, v any) { _ = binary.Write(w, binary.LittleEndian, v) }
	d.Write([]byte{4, 1})
	put(&d, uint16(42))
	put(&d, p.number)
	put(&d, p.start)
	put(&d, p.size)
	d.Write(p.guid)
	d.Write([]byte{2, 2, 4, 4})
	put(&d, uint16(4+len(path)))
	d.Write(path)
	d.Write([]byte{0x7f, 0xff, 4, 0})
	put(&b, uint32(1)) // active
	put(&b, uint16(d.Len()))
	b.Write(utf16le(title))
	b.Write(d.Bytes())
	return b.Bytes()
}

// entryTitle: the title of a boot entry, as Linux shows it (its attributes first).
func entryTitle(b []byte) string {
	var u []uint16
	for i := 10; i+1 < len(b); i += 2 {
		c := binary.LittleEndian.Uint16(b[i:])
		if c == 0 {
			break
		}
		u = append(u, c)
	}
	return string(utf16.Decode(u))
}

// startNext: have the firmware start this partition's loader at the next boot. The title of our
// entry says when that was done lately.
func startNext(p partition, file string, now time.Time) error {
	free, ours, tried := -1, -1, []string{}
	for n := 0; n < 0x2000 && ours < 0; n++ {
		b, err := os.ReadFile(filepath.Join(efivars, fmt.Sprintf("Boot%04X", n)+efiGlobal))
		if err != nil {
			if free < 0 && os.IsNotExist(err) {
				free = n
			}
			continue
		}
		if t, is := strings.CutPrefix(entryTitle(b), ourEntry); is {
			ours = n
			for _, s := range strings.Fields(t) {
				if at, err := strconv.ParseInt(s, 10, 64); err == nil && now.Sub(time.Unix(at, 0)).Abs() < startsKept {
					tried = append(tried, s)
				}
			}
		}
	}
	if len(tried) >= maxStarts {
		return fmt.Errorf("it was started %d times just now, and this image came up again", len(tried))
	}
	if ours < 0 {
		ours = free
	}
	if ours < 0 {
		return errors.New("the firmware has no room for a boot entry")
	}
	title := ourEntry + strings.Join(append(tried, strconv.FormatInt(now.Unix(), 10)), " ")
	if err := writeEFI(fmt.Sprintf("Boot%04X", ours), loadOption(title, p, file)); err != nil {
		return err
	}
	return writeEFI("BootNext", binary.LittleEndian.AppendUint16(nil, uint16(ours)))
}

// partitionOf: where a partition is on its disk.
func partitionOf(dev, guid string) (p partition, err error) {
	if p.guid, err = guidBytes(guid); err != nil {
		return p, err
	}
	dir, err := filepath.EvalSymlinks(filepath.Join(sysBlock, filepath.Base(dev)))
	if err != nil {
		return p, err
	}
	number := func(f string) uint64 {
		b, e := os.ReadFile(filepath.Join(dir, f))
		n, e2 := strconv.ParseUint(strings.TrimSpace(string(b)), 10, 64)
		if err == nil {
			err = errors.Join(e, e2)
		}
		return n
	}
	block := number("../queue/logical_block_size") / 512
	p.number, p.start, p.size = uint32(number("partition")), number("start"), number("size")
	if err == nil && block == 0 {
		err = errors.New("the disk does not say its block size")
	}
	if err == nil {
		p.start, p.size = p.start/block, p.size/block
	}
	return p, err
}

// startDisk: the same, for the /boot that is mounted at DIR from the file system ON.
func startDisk(on func(blockDevice) bool, dir string) error {
	if !exists("/sys/firmware/efi") {
		return errors.New("only UEFI can be told what to start next")
	}
	file := loaderIn(dir)
	if file == "" {
		return errors.New("no boot loader in /boot/EFI")
	}
	part, _ := partitionWith(on)
	if part.PartUUID == "" {
		return errors.New("/boot is not a partition of its own")
	}
	p, err := partitionOf(part.Name, part.PartUUID)
	if err != nil {
		return err
	}
	return startNext(p, file, time.Now())
}
