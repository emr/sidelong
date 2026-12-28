package input

import (
	"errors"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

var (
	user32             = windows.NewLazySystemDLL("user32.dll")
	hid                = windows.NewLazySystemDLL("hid.dll")
	cfgmgr             = windows.NewLazySystemDLL("cfgmgr32.dll")
	getRawDeviceList   = user32.NewProc("GetRawInputDeviceList")
	getRawDeviceInfo   = user32.NewProc("GetRawInputDeviceInfoW")
	registerRawDevices = user32.NewProc("RegisterRawInputDevices")
	getRawInputData    = user32.NewProc("GetRawInputData")
	registerClass      = user32.NewProc("RegisterClassExW")
	createWindow       = user32.NewProc("CreateWindowExW")
	defWindowProc      = user32.NewProc("DefWindowProcW")
	getMessage         = user32.NewProc("GetMessageW")
	dispatchMessage    = user32.NewProc("DispatchMessageW")
	postThreadMessage  = user32.NewProc("PostThreadMessageW")
	getProductString   = hid.NewProc("HidD_GetProductString")
	getPreparsedData   = hid.NewProc("HidD_GetPreparsedData")
	freePreparsedData  = hid.NewProc("HidD_FreePreparsedData")
	getCaps            = hid.NewProc("HidP_GetCaps")
	interfaceListSize  = cfgmgr.NewProc("CM_Get_Device_Interface_List_SizeW")
	interfaceList      = cfgmgr.NewProc("CM_Get_Device_Interface_ListW")
	locateNode         = cfgmgr.NewProc("CM_Locate_DevNodeW")
	getParent          = cfgmgr.NewProc("CM_Get_Parent")
	getDeviceID        = cfgmgr.NewProc("CM_Get_Device_IDW")
	deviceListSize     = cfgmgr.NewProc("CM_Get_Device_ID_List_SizeW")
	deviceList         = cfgmgr.NewProc("CM_Get_Device_ID_ListW")
	getProperty        = cfgmgr.NewProc("CM_Get_DevNode_PropertyW")
	hidInterface       = windows.GUID{Data1: 0x4D1E55B2, Data2: 0xF16F, Data3: 0x11CF, Data4: [8]byte{0x88, 0xCB, 0x00, 0x11, 0x11, 0x00, 0x00, 0x30}}
	// Whether a Bluetooth device is connected. Windows' headers don't have this one.
	connected  = windows.DEVPROPKEY{FmtID: windows.DEVPROPGUID{Data1: 0x83DA6326, Data2: 0x97A6, Data3: 0x4088, Data4: [8]byte{0x94, 0x53, 0xA1, 0x92, 0x3F, 0x57, 0x3B, 0x29}}, PID: 15}
	errTimeout = errors.New("timeout")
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
		if d, group, ok := describePath(path); ok {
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
		d, own, _ := describePath(all[0].path)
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
			d.asReceiver(usbSerial(all[0].path))
			if d.Vendor == logitech {
				d.hidpp = vendorInterface(own, longLength, "")
				d.hidppShort = vendorInterface(own, shortLength, d.hidpp)
			}
		}
		if d.Vendor == logitech && d.Bus == "bluetooth" {
			d.hidpp = vendorInterface(own, longLength, "")
		}
		found = append(found, d)
	}
	return found
}

// usbSerial is the serial number of the USB device that this is a part of.
func usbSerial(path string) string {
	id := instance(path)
	for range 3 { // the device, or its part and then the device
		id = parent(id)
		if serial, ok := serialOf(id); ok {
			return serial
		}
	}
	return ""
}

// vendorInterface finds the part of a Logitech device that takes HID++ messages of a length. `beside`: on the same interface as
// this one, because there can be two receivers.
func vendorInterface(group string, length uint16, beside string) string {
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
		if _, g, ok := describePath(path); ok && strings.EqualFold(g, group) && takesReports(path, length) && (beside == "" || interfaceOf(path) == interfaceOf(beside)) {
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

func openFile(path string, access uint32) (windows.Handle, error) {
	p, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return 0, err
	}
	return windows.CreateFile(p, access, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE, nil, windows.OPEN_EXISTING,
		windows.FILE_FLAG_OVERLAPPED, 0)
}

type fileChannel struct{ handle windows.Handle }

func open(path string) (channel, error) {
	h, err := openFile(path, windows.GENERIC_READ|windows.GENERIC_WRITE)
	if err != nil {
		return nil, err
	}
	return fileChannel{h}, nil
}

// openReceiver opens what carries a receiver's messages. Windows only lets each part have its own.
func openReceiver(d Device) ([]channel, error) {
	short, err := open(d.hidppShort)
	if err != nil {
		return nil, err
	}
	long, err := open(d.hidpp)
	if err != nil {
		short.close()
		return nil, err
	}
	return []channel{short, long}, nil
}

func (c fileChannel) close() { windows.CloseHandle(c.handle) }

func (c fileChannel) write(report []byte) error {
	_, err := c.transfer(time.Second, func(o *windows.Overlapped) error {
		return windows.WriteFile(c.handle, report, nil, o)
	})
	return err
}

func (c fileChannel) read(timeout time.Duration) ([]byte, error) {
	buf := make([]byte, 64)
	n, err := c.transfer(timeout, func(o *windows.Overlapped) error { return windows.ReadFile(c.handle, buf, nil, o) })
	if errors.Is(err, errTimeout) {
		return nil, nil
	}
	return buf[:n], err
}

func (c fileChannel) transfer(timeout time.Duration, start func(*windows.Overlapped) error) (uint32, error) {
	event, err := windows.CreateEvent(nil, 1, 0, nil)
	if err != nil {
		return 0, err
	}
	defer windows.CloseHandle(event)
	o := &windows.Overlapped{HEvent: event}
	if err := start(o); err != nil && !errors.Is(err, windows.ERROR_IO_PENDING) {
		return 0, err
	}
	var n uint32
	if r, _ := windows.WaitForSingleObject(event, uint32(timeout.Milliseconds())+1); r != windows.WAIT_OBJECT_0 {
		windows.CancelIoEx(c.handle, o)
		windows.GetOverlappedResult(c.handle, o, &n, true) // the buffer is in use until it's really cancelled
		return 0, errTimeout
	}
	err = windows.GetOverlappedResult(c.handle, o, &n, false)
	return n, err
}

type windowClass struct {
	size, style                        uint32
	procedure                          uintptr
	classExtra, windowExtra            int32
	instance, icon, cursor, background uintptr
	menu, name                         *uint16
	smallIcon                          uintptr
}

type rawInputDevice struct {
	page, usage uint16
	flags       uint32
	window      uintptr
}

type message struct {
	window       uintptr
	id           uint32
	wide, long   uintptr
	time         uint32
	x, y, unused int32
}

type rawKey struct {
	kind, size           uint32
	device, wide         uintptr
	scan, flags, _, vkey uint16
	message, extra       uint32
	_                    [16]byte
}

var keyDown func(device uintptr)

var windowProcedure = syscall.NewCallback(func(window, id, wide, long uintptr) uintptr {
	const inputMessage, inputData, keyboard, released = 0x00FF, 0x10000003, 1, 1
	if id == inputMessage && keyDown != nil {
		var k rawKey
		size := uint32(unsafe.Sizeof(k))
		n, _, _ := getRawInputData.Call(long, inputData, uintptr(unsafe.Pointer(&k)), uintptr(unsafe.Pointer(&size)), 16+unsafe.Sizeof(uintptr(0)))
		if int32(n) > 0 && k.kind == keyboard && k.flags&released == 0 {
			keyDown(k.device)
		}
	}
	r, _, _ := defWindowProc.Call(window, id, wide, long)
	return r
})

// watchKeys gets raw input in a window that never shows. Windows then tells which keyboard a key is on.
func watchKeys(w *Watcher, wanted map[string]bool, pressed func(string), stop <-chan struct{}) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	name := windows.StringToUTF16Ptr("SidelongAgentKeys")
	class := windowClass{procedure: windowProcedure, name: name}
	class.size = uint32(unsafe.Sizeof(class))
	registerClass.Call(uintptr(unsafe.Pointer(&class)))
	const messageOnly = ^uintptr(2)
	window, _, _ := createWindow.Call(0, uintptr(unsafe.Pointer(name)), 0, 0, 0, 0, 0, 0, messageOnly, 0, 0, 0)
	if window == 0 {
		return
	}
	known := map[uintptr]string{}
	keyDown = func(device uintptr) {
		id, ok := known[device]
		if !ok {
			path := rawName(device)
			w.mu.Lock()
			for _, d := range w.list {
				for _, p := range d.keys {
					if strings.EqualFold(p, path) {
						id = d.ID
					}
				}
			}
			w.mu.Unlock()
			if id != "" { // it may not be listed yet
				known[device] = id
			}
		}
		if wanted[id] {
			pressed(id)
		}
	}
	const background, remove = 0x100, 0x1
	device := rawInputDevice{page: 1, usage: 6, flags: background, window: window}
	registerRawDevices.Call(uintptr(unsafe.Pointer(&device)), 1, unsafe.Sizeof(device))
	thread := windows.GetCurrentThreadId()
	go func() {
		<-stop
		const quit = 0x0012
		postThreadMessage.Call(uintptr(thread), quit, 0, 0)
	}()
	var m message
	for {
		if r, _, _ := getMessage.Call(uintptr(unsafe.Pointer(&m)), 0, 0, 0); int32(r) <= 0 {
			break
		}
		dispatchMessage.Call(uintptr(unsafe.Pointer(&m)))
	}
	device = rawInputDevice{page: 1, usage: 6, flags: remove}
	registerRawDevices.Call(uintptr(unsafe.Pointer(&device)), 1, unsafe.Sizeof(device))
	user32.NewProc("DestroyWindow").Call(window)
	keyDown = nil
}
