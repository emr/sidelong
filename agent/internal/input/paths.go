package input

import (
	"regexp"
	"strconv"
	"strings"
)

// Windows tells most about a device in its path and in what it calls the device's parent. They're only text, so every
// system can test this.

var (
	// Bluetooth puts the number's source before it: 02 and four digits, or 0002 and four digits on older devices.
	ids            = regexp.MustCompile(`(?i)VID[_&][0-9a-f]{0,4}([0-9a-f]{4})[_&]PID[_&]([0-9a-f]{4})`)
	pathAddress    = regexp.MustCompile(`(?i)_REV&[0-9a-f]+_([0-9a-f]{12})`)
	parentsAddress = regexp.MustCompile(`(?i)&([0-9a-f]{12})_C[0-9a-f]{8}$`)
)

// describePath reads a device's ids and bus from its path, e.g. \\?\HID#VID_046D&PID_C52B&MI_01#8&… on USB or, over
// Bluetooth, \\?\HID#{00001812-0000-1000-8000-00805f9b34fb}_Dev_VID&02046d_PID&b034_REV&0011_c0ffee… and
// \\?\HID#{00001124-0000-1000-8000-00805f9b34fb}_VID&000205ac_PID&0255&Col01#b&….
func describePath(path string) (d Device, group string, ok bool) {
	m := ids.FindStringSubmatch(path)
	if m == nil || !strings.HasPrefix(strings.ToUpper(path), `\\?\HID#`) {
		return d, "", false // the computer's own keyboard (ACPI), or one that a remote session made
	}
	vendor, _ := strconv.ParseInt(m[1], 16, 32)
	product, _ := strconv.ParseInt(m[2], 16, 32)
	d = Device{Vendor: int(vendor), Product: int(product), Bus: "usb"}
	lower := strings.ToLower(path)
	if strings.Contains(lower, "{00001812-") || strings.Contains(lower, "{00001124-") {
		d.Bus = "bluetooth"
	}
	if m := pathAddress.FindStringSubmatch(path); m != nil {
		d.address = strings.ToLower(m[1])
	}
	return d, strings.ToLower(m[1] + ":" + m[2] + ":" + d.address), true
}

// instance is the device's own id, which its path is made of.
func instance(path string) string {
	path = strings.TrimPrefix(path, `\\?\`)
	if i := strings.LastIndex(path, "#{"); i > 0 {
		path = path[:i]
	}
	return strings.ReplaceAll(path, "#", `\`)
}

// addressOf reads an older Bluetooth device's address from its parent's id: BTHENUM\{00001124-…}_VID&…\a&…&0&c0ffee…_C00000000.
func addressOf(parent string) string {
	if m := parentsAddress.FindStringSubmatch(parent); m != nil {
		return strings.ToLower(m[1])
	}
	return ""
}

// serialOf reads the serial number from a USB device's id. Without one, Windows makes up something with an & in it.
func serialOf(id string) (serial string, ok bool) {
	parts := strings.Split(id, `\`)
	if len(parts) != 3 || !strings.EqualFold(parts[0], "USB") || strings.Contains(strings.ToUpper(parts[1]), "&MI_") {
		return "", false
	}
	if strings.Contains(parts[2], "&") {
		return "", true
	}
	return parts[2], true
}

// interfaceOf is what the paths of one interface's parts have in common: \\?\hid#vid_046d&pid_c548&mi_02&col01#8&1a2b3c&0&0000#{…}
// and …&col02#8&1a2b3c&0&0001#{…}.
func interfaceOf(path string) string {
	path = strings.ToLower(instance(path))
	if i := strings.LastIndex(path, "&"); i > 0 {
		path = path[:i]
	}
	return column.ReplaceAllString(path, "")
}

var column = regexp.MustCompile(`&col[0-9a-f]+`)
