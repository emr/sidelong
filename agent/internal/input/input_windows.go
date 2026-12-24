package input

import (
	"errors"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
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
	hidInterface       = windows.GUID{Data1: 0x4D1E55B2, Data2: 0xF16F, Data3: 0x11CF, Data4: [8]byte{0x88, 0xCB, 0x00, 0x11, 0x11, 0x00, 0x00, 0x30}}
	ids                = regexp.MustCompile(`(?i)VID[_&](?:0[012])?([0-9a-f]{4}).*?PID[_&]([0-9a-f]{4})`)
	address            = regexp.MustCompile(`(?i)_REV&[0-9a-f]+_([0-9a-f]{12})`)
	errTimeout         = errors.New("timeout")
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

// describePath reads a device's ids and bus from its path, e.g. \\?\HID#VID_046D&PID_C52B&MI_01#8&… on USB or
// \\?\HID#{00001812-0000-1000-8000-00805f9b34fb}_Dev_VID&02046d_PID&b034_REV&0011_c0ffee… over Bluetooth.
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
	if m := address.FindStringSubmatch(path); m != nil {
		d.address = m[1]
	}
	return d, m[1] + ":" + m[2] + ":" + strings.ToLower(d.address), true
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
	parts := map[string][]part{}
	var order []string
	for _, r := range rawDevices() {
		const mouse, keyboard = 0, 1
		if r.kind != mouse && r.kind != keyboard {
			continue
		}
		path := rawName(r.handle)
		if _, group, ok := describePath(path); ok {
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
		d, _, _ := describePath(all[0].path)
		d.Name = productName(all[0].path)
		kind := "mouse"
		if all[0].kind == 1 {
			kind = "keyboard"
		}
		d.finish(kind)
		if d.isReceiver() {
			continue
		}
		for _, p := range all {
			if p.kind == 1 {
				d.keys = append(d.keys, p.path)
			}
		}
		if d.Vendor == logitech && d.Bus == "bluetooth" {
			d.hidpp = vendorInterface(group)
		}
		found = append(found, d)
	}
	return found
}

// vendorInterface finds the part of a Logitech device that takes HID++ (usage page 0xFF43).
func vendorInterface(group string) string {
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
		if _, g, ok := describePath(path); ok && strings.EqualFold(g, group) && usagePage(path) == 0xFF43 {
			return path
		}
	}
	return ""
}

func usagePage(path string) uint16 {
	h, err := openFile(path, 0)
	if err != nil {
		return 0
	}
	defer windows.CloseHandle(h)
	var data uintptr
	if ok, _, _ := getPreparsedData.Call(uintptr(h), uintptr(unsafe.Pointer(&data))); ok&0xFF == 0 {
		return 0
	}
	defer freePreparsedData.Call(data)
	var caps [32]uint16 // HIDP_CAPS: usage, usage page, …
	getCaps.Call(data, uintptr(unsafe.Pointer(&caps[0])))
	return caps[1]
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
			known[device] = id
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
