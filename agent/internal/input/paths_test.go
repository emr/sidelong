package input

import "testing"

func TestWindowsPaths(t *testing.T) {
	const (
		older  = `\\?\HID#{00001124-0000-1000-8000-00805f9b34fb}_VID&000205ac_PID&0255&Col01#b&1a2b3c&0&0000#{884b96c3-56ef-11d1-bc8c-00a0c91405dd}`
		newer  = `\\?\HID#{00001812-0000-1000-8000-00805f9b34fb}_Dev_VID&02046d_PID&b034_REV&0003_C0FFEE000001&Col01#c&1a2b3c&0&0000#{378de44c-56ef-11d1-bc8c-00a0c91405dd}`
		cable  = `\\?\HID#VID_046D&PID_C534&MI_00#8&1a2b3c&0&0000#{884b96c3-56ef-11d1-bc8c-00a0c91405dd}`
		parent = `BTHENUM\{00001124-0000-1000-8000-00805f9b34fb}_VID&000205ac_PID&0255\a&1a2b3c&0&C0FFEE000002_C00000000`
	)
	for path, want := range map[string]Device{
		older: {Vendor: 0x05AC, Product: 0x0255, Bus: "bluetooth"},
		newer: {Vendor: 0x046D, Product: 0xB034, Bus: "bluetooth", address: "c0ffee000001"},
		cable: {Vendor: 0x046D, Product: 0xC534, Bus: "usb"},
	} {
		d, _, ok := describePath(path)
		if !ok || d.Vendor != want.Vendor || d.Product != want.Product || d.Bus != want.Bus || d.address != want.address {
			t.Errorf("%s: %+v", path, d)
		}
	}
	if _, _, ok := describePath(`\\?\ACPI#PNP0303#4&1a2b3c&0#{884b96c3-56ef-11d1-bc8c-00a0c91405dd}`); ok {
		t.Error("the computer's own keyboard")
	}
	if got := instance(older); got != `HID\{00001124-0000-1000-8000-00805f9b34fb}_VID&000205ac_PID&0255&Col01\b&1a2b3c&0&0000` {
		t.Error(got)
	}
	if got := addressOf(parent); got != "c0ffee000002" || addressOf(`USB\VID_046D&PID_C534\5&1a2b3c&0&1`) != "" {
		t.Error(got)
	}
}
