package input

import (
	"sort"
	"strconv"
	"strings"
	"sync"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

var (
	user32            = windows.NewLazySystemDLL("user32.dll")
	hid               = windows.NewLazySystemDLL("hid.dll")
	cfgmgr            = windows.NewLazySystemDLL("cfgmgr32.dll")
	getRawDeviceList  = user32.NewProc("GetRawInputDeviceList")
	getRawDeviceInfo  = user32.NewProc("GetRawInputDeviceInfoW")
	getProductString  = hid.NewProc("HidD_GetProductString")
	getPreparsedData  = hid.NewProc("HidD_GetPreparsedData")
	freePreparsedData = hid.NewProc("HidD_FreePreparsedData")
	getCaps           = hid.NewProc("HidP_GetCaps")
	interfaceListSize = cfgmgr.NewProc("CM_Get_Device_Interface_List_SizeW")
	interfaceList     = cfgmgr.NewProc("CM_Get_Device_Interface_ListW")
	locateNode        = cfgmgr.NewProc("CM_Locate_DevNodeW")
	getParent         = cfgmgr.NewProc("CM_Get_Parent")
	getDeviceID       = cfgmgr.NewProc("CM_Get_Device_IDW")
	deviceListSize    = cfgmgr.NewProc("CM_Get_Device_ID_List_SizeW")
	deviceList        = cfgmgr.NewProc("CM_Get_Device_ID_ListW")
	getProperty       = cfgmgr.NewProc("CM_Get_DevNode_PropertyW")
	hidInterface      = windows.GUID{Data1: 0x4D1E55B2, Data2: 0xF16F, Data3: 0x11CF, Data4: [8]byte{0x88, 0xCB, 0x00, 0x11, 0x11, 0x00, 0x00, 0x30}}
	// Whether a Bluetooth device is connected. Windows' headers don't have this one.
	connected = windows.DEVPROPKEY{FmtID: windows.DEVPROPGUID{Data1: 0x83DA6326, Data2: 0x97A6, Data3: 0x4088, Data4: [8]byte{0x94, 0x53, 0xA1, 0x92, 0x3F, 0x57, 0x3B, 0x29}}, PID: 15}
)

type rawDevice struct {
	handle uintptr
	kind   uint32
}

func rawDevices() []rawDevice {
	var n uint32
	size := unsafe.Sizeof(rawDevice{})
	getRawDeviceList.Call(0, uintptr(unsafe.Pointer(&n)), size)
	if n == 0 {
		return nil
	}
	n += 8
	all := make([]rawDevice, n)
	got, _, _ := getRawDeviceList.Call(uintptr(unsafe.Pointer(&all[0])), uintptr(unsafe.Pointer(&n)), size)
	if int32(got) < 0 {
		return nil
	}
	return all[:got]
}

func fingerprint() string {
	var all []string
	for _, d := range rawDevices() {
		all = append(all, strconv.FormatUint(uint64(d.handle), 16))
	}
	olderDevices.Range(func(address, _ any) bool {
		all = append(all, address.(string)+strconv.FormatBool(isConnected(address.(string))))
		return true
	})
	sort.Strings(all)
	return strings.Join(all, " ")
}

func rawName(handle uintptr) string {
	const deviceName = 0x20000007
	var n uint32
	getRawDeviceInfo.Call(handle, deviceName, 0, uintptr(unsafe.Pointer(&n)))
	if n == 0 || n > 4096 {
		return ""
	}
	buf := make([]uint16, n+1)
	getRawDeviceInfo.Call(handle, deviceName, uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&n)))
	return windows.UTF16ToString(buf)
}

func locate(instance string) (node uint32, ok bool) {
	id, err := windows.UTF16PtrFromString(instance)
	if err != nil {
		return 0, false
	}
	r, _, _ := locateNode.Call(uintptr(unsafe.Pointer(&node)), uintptr(unsafe.Pointer(id)), 0)
	return node, r == 0
}

// parent is the id of the device that this one is a part of.
func parent(instance string) string {
	node, ok := locate(instance)
	if !ok {
		return ""
	}
	var above uint32
	if r, _, _ := getParent.Call(uintptr(unsafe.Pointer(&above)), uintptr(node), 0); r != 0 {
		return ""
	}
	buf := make([]uint16, 512)
	if r, _, _ := getDeviceID.Call(uintptr(above), uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)), 0); r != 0 {
		return ""
	}
	return windows.UTF16ToString(buf)
}

// olderDevice is one that Windows goes on listing after it left (Bluetooth before LE).
type olderDevice struct {
	node string // the id of the node that knows better
	isOn bool   // what that told last
}

var olderDevices sync.Map // by address

// isConnected goes by the last answer when Windows doesn't tell, and is true before the first.
func isConnected(address string) bool {
	d := olderDevice{isOn: true}
	if known, ok := olderDevices.Load(address); ok {
		d = known.(olderDevice)
	}
	node, ok := locate(d.node)
	if d.node == "" || !ok { // new, or paired again
		d.node, node, ok = bluetoothNode(address)
	}
	if ok {
		if on, ok := readsConnected(node); ok {
			d.isOn = on
		}
	}
	olderDevices.Store(address, d)
	return d.isOn
}

func readsConnected(node uint32) (on, ok bool) {
	var kind uint32
	var value [1]byte
	size := uint32(len(value))
	r, _, _ := getProperty.Call(uintptr(node), uintptr(unsafe.Pointer(&connected)), uintptr(unsafe.Pointer(&kind)),
		uintptr(unsafe.Pointer(&value[0])), uintptr(unsafe.Pointer(&size)), 0)
	return value[0] != 0, r == 0 && windows.DEVPROPTYPE(kind) == windows.DEVPROP_TYPE_BOOLEAN
}

// bluetoothNode finds the one that's there now: one from another Bluetooth adapter can still be listed.
func bluetoothNode(address string) (id string, node uint32, ok bool) {
	filter, err := windows.UTF16PtrFromString(`BTHENUM\Dev_` + address)
	if err != nil {
		return "", 0, false
	}
	const byEnumerator = 1
	var n uint32
	if r, _, _ := deviceListSize.Call(uintptr(unsafe.Pointer(&n)), uintptr(unsafe.Pointer(filter)), byEnumerator); r != 0 || n < 2 {
		return "", 0, false
	}
	buf := make([]uint16, n)
	if r, _, _ := deviceList.Call(uintptr(unsafe.Pointer(filter)), uintptr(unsafe.Pointer(&buf[0])), uintptr(n), byEnumerator); r != 0 {
		return "", 0, false
	}
	for len(buf) > 0 && buf[0] != 0 {
		id = windows.UTF16ToString(buf)
		if node, ok = locate(id); ok {
			return id, node, true
		}
		buf = buf[min(len(buf), len(windows.StringToUTF16(id))):]
	}
	return "", 0, false
}

// bluetoothName is what the device calls itself. Its driver only knows its chip's name, or none.
func bluetoothName(address string) string {
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, `SYSTEM\CurrentControlSet\Services\BTHPORT\Parameters\Devices\`+address, registry.QUERY_VALUE)
	if err != nil {
		return ""
	}
	defer k.Close()
	name, _, _ := k.GetBinaryValue("Name")
	return strings.TrimSpace(strings.TrimRight(string(name), "\x00"))
}

func productName(path string) string {
	h, err := openFile(path, 0)
	if err != nil {
		return ""
	}
	defer windows.CloseHandle(h)
	buf := make([]uint16, 127)
	if ok, _, _ := getProductString.Call(uintptr(h), uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)*2)); ok&0xFF == 0 {
		return ""
	}
	return strings.TrimSpace(windows.UTF16ToString(buf))
}

func list() []Device {
	type part struct {
		path string
		kind uint32
	}
	addresses := map[string]string{}
	parts := map[string][]part{}
	var order []string
	for _, r := range rawDevices() {
		const mouse, keyboard = 0, 1
		if r.kind != mouse && r.kind != keyboard {
			continue
		}
		path := rawName(r.handle)
		if d, group, ok := groupOf(path); ok {
			if d.Bus == "bluetooth" && d.address == "" {
				if d.address = addressOf(parent(instance(path))); d.address != "" {
					if !isConnected(d.address) {
						continue
					}
					group += d.address
				}
			}
			addresses[group] = d.address
			if parts[group] == nil {
				order = append(order, group)
			}
			parts[group] = append(parts[group], part{path, r.kind})
		}
	}
	sort.Strings(order)
	var found []Device
	for _, group := range order {
		all := parts[group]
		sort.Slice(all, func(a, b int) bool { return strings.ToLower(all[a].path) < strings.ToLower(all[b].path) })
		d, own, _ := groupOf(all[0].path)
		if d.address = addresses[group]; d.address != "" {
			d.Name = bluetoothName(d.address)
		}
		if d.Name == "" {
			d.Name = productName(all[0].path)
		}
		kind := "mouse"
		if all[0].kind == 1 {
			kind = "keyboard"
		}
		d.finish(kind)
		if notInput.MatchString(d.Name) {
			continue
		}
		for _, p := range all {
			if p.kind == 1 {
				d.keys = append(d.keys, p.path)
			}
		}
		if d.looksLikeReceiver() {
			d.place = usbDevice(all[0].path)
			serial, _ := serialOf(d.place)
			d.asReceiver(serial)
			if d.Vendor == logitech {
				d.hidpp, d.hidppShort = vendorInterface(own, longLength), vendorInterface(own, shortLength)
			}
		}
		if d.Vendor == logitech && d.Bus == "bluetooth" {
			d.hidpp = vendorInterface(own, longLength)
		}
		found = append(found, d)
	}
	return unique(found)
}

// groupOf is like describePath, with the USB device in the group: two of the same model are two.
func groupOf(path string) (d Device, group string, ok bool) {
	if d, group, ok = describePath(path); d.Bus == "usb" {
		group += strings.ToLower(usbDevice(path))
	}
	return d, group, ok
}

// usbDevice is the id of the USB device that this is a part of.
func usbDevice(path string) string {
	id := instance(path)
	for range 3 { // the device, or its part and then the device
		id = parent(id)
		if _, ok := serialOf(id); ok {
			return id
		}
	}
	return ""
}

// vendorInterface finds the part of a Logitech device that takes HID++ messages of a length.
func vendorInterface(group string, length uint16) string {
	var n uint32
	guid := uintptr(unsafe.Pointer(&hidInterface))
	if r, _, _ := interfaceListSize.Call(uintptr(unsafe.Pointer(&n)), guid, 0, 0); r != 0 || n < 2 {
		return ""
	}
	buf := make([]uint16, n)
	if r, _, _ := interfaceList.Call(guid, 0, uintptr(unsafe.Pointer(&buf[0])), uintptr(n), 0); r != 0 {
		return ""
	}
	for len(buf) > 0 && buf[0] != 0 {
		path := windows.UTF16ToString(buf)
		buf = buf[min(len(buf), len(windows.StringToUTF16(path))):]
		if _, g, ok := groupOf(path); ok && strings.EqualFold(g, group) && takesReports(path, length) {
			return path
		}
	}
	return ""
}

// takesReports goes by their length, because the page differs: it's 0xFF43 with Bluetooth LE.
func takesReports(path string, length uint16) bool {
	h, err := openFile(path, 0)
	if err != nil {
		return false
	}
	defer windows.CloseHandle(h)
	var data uintptr
	if ok, _, _ := getPreparsedData.Call(uintptr(h), uintptr(unsafe.Pointer(&data))); ok&0xFF == 0 {
		return false
	}
	defer freePreparsedData.Call(data)
	var caps [32]uint16 // HIDP_CAPS: usage, usage page, longest input, longest output, …
	getCaps.Call(data, uintptr(unsafe.Pointer(&caps[0])))
	return caps[1] == 0xFF43 || caps[1] >= 0xFF00 && caps[2] == length && caps[3] == length
}
