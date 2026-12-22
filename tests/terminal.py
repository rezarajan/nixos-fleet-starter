# Guided `fleet set` in a terminal, as you use it: search the lists by typing, go back to an
# answer with shift+tab, then Run from the summary. Run by tests/journeys.sh, in a fleet repo:
#   python3 terminal.py <fleet-guide> <repo>      (sets keyboardLayout to fr)
import fcntl, os, pty, select, struct, sys, termios, time

guide, repo = sys.argv[1], sys.argv[2]
pid, fd = pty.fork()
if pid == 0:
    os.chdir(repo)
    os.environ["TERM"] = "xterm-256color"
    os.execv(guide, [guide, "set"])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
seen = b""  # what was drawn since the last wait
ended = False


def read(seconds):
    global seen, ended
    end = time.time() + seconds
    while time.time() < end and not ended:
        if not select.select([fd], [], [], 0.05)[0]:
            continue
        try:
            data = os.read(fd, 65536)
        except OSError:  # it ended
            ended = True
            _, status = os.waitpid(pid, 0)
            if os.waitstatus_to_exitcode(status) != 0:
                sys.exit("FAIL: fleet set failed; last drawn: %r" % seen[-800:])
            break
        seen += data
        # Answer what programs ask the terminal: its background colour, the cursor position.
        if b"\x1b]11;?" in data:
            os.write(fd, b"\x1b]11;rgb:0000/0000/0000\x1b\\")
        if b"\x1b[6n" in data:
            os.write(fd, b"\x1b[1;1R")
    return not ended


def wait(*texts, seconds=30):
    global seen
    end = time.time() + seconds
    while time.time() < end:
        running = read(0.2)
        if all(t.encode() in seen for t in texts):
            seen = b""
            return
        if not running:
            break
    sys.exit("FAIL: never drew %r; last drawn: %r" % (texts, seen[-800:]))


def keys(text):
    os.write(fd, text.encode())
    read(0.5)


ENTER, BACK = "\r", "\x1b[Z"
wait("What to change", "fleet-wide")
keys(ENTER)  # fleet-wide, the first line
wait("Which setting")
keys("keyboard")  # search
keys(ENTER)
wait("New value")
keys(BACK)  # back to the setting: it is still chosen
wait("Which setting")
keys(ENTER)
wait("New value")
keys("set fr ")  # search
keys(ENTER)
wait("Start over")  # the summary's menu
keys(ENTER)  # Run
while read(1):
    pass
print("terminal: fleet set ran, searched and went back")
