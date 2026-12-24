package monitor

import (
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"golang.org/x/sys/unix"
)

var (
	sysfs = "/sys/class/drm"
	busMu sync.Mutex
	// The I²C bus of each monitor whose connector doesn't name one, found by reading the EDID on every bus.
	searched = map[string]string{}
)

// List returns the connected monitors.
func List() (found []Monitor) {
	files, _ := filepath.Glob(sysfs + "/card*-*/edid")
	for _, file := range files {
		data, _ := os.ReadFile(file)
		m, ok := ParseEDID(data)
		if !ok || strings.Contains(file, "-eDP-") || strings.Contains(file, "-LVDS-") {
			continue // nothing connected, or a laptop's own screen
		}
		m.Handle = bus(filepath.Dir(file), data)
		found = append(found, m)
	}
	return found
}

func bus(connector string, edid []byte) string {
	// HDMI and DVI link to their bus as "ddc", DisplayPort has it in its own folder.
	for _, pattern := range []string{"/ddc/i2c-dev/i2c-*", "/i2c-*"} {
		if hits, _ := filepath.Glob(connector + pattern); len(hits) > 0 {
			return "/dev/" + filepath.Base(hits[0])
		}
	}
	busMu.Lock()
	defer busMu.Unlock()
	key := string(edid[:128])
	if known, ok := searched[key]; ok {
		return known
	}
	paths, _ := filepath.Glob("/dev/i2c-*")
	for _, path := range paths {
		if there, err := transfer(path, 0x50, []byte{0}, 128, 0); err == nil && string(there) == key {
			searched[key] = path
			return path
		}
	}
	return ""
}

func transfer(path string, address int, out []byte, reply int, wait time.Duration) ([]byte, error) {
	if path == "" {
		return nil, errNoAnswer
	}
	fd, err := unix.Open(path, unix.O_RDWR|unix.O_CLOEXEC, 0)
	if err != nil {
		return nil, err
	}
	defer unix.Close(fd)
	const i2cSlave = 0x0703
	if err := unix.IoctlSetInt(fd, i2cSlave, address); err != nil {
		return nil, err
	}
	if _, err := unix.Write(fd, out); err != nil || reply == 0 {
		return nil, err
	}
	time.Sleep(wait)
	buf := make([]byte, reply)
	n, err := unix.Read(fd, buf)
	if err != nil {
		return nil, err
	}
	return buf[:n], nil
}

func getVCP(path string, code byte) (int, error) {
	r, err := transfer(path, 0x37, packet(0x01, code), 11, 40*time.Millisecond)
	if err != nil {
		return 0, err
	}
	return parseReply(r, code)
}

func setVCP(path string, code byte, value int) error {
	return sendPacket(path, packet(0x03, code, byte(value>>8), byte(value)))
}

func sendPacket(path string, packet []byte) error {
	_, err := transfer(path, 0x37, packet, 0, 0)
	return err
}
