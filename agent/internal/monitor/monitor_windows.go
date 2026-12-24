package monitor

import (
	"strings"
	"sync"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

var (
	user32                  = windows.NewLazySystemDLL("user32.dll")
	dxva2                   = windows.NewLazySystemDLL("dxva2.dll")
	enumDisplayMonitors     = user32.NewProc("EnumDisplayMonitors")
	getMonitorInfo          = user32.NewProc("GetMonitorInfoW")
	enumDisplayDevices      = user32.NewProc("EnumDisplayDevicesW")
	countPhysicalMonitors   = dxva2.NewProc("GetNumberOfPhysicalMonitorsFromHMONITOR")
	getPhysicalMonitors     = dxva2.NewProc("GetPhysicalMonitorsFromHMONITOR")
	destroyPhysicalMonitors = dxva2.NewProc("DestroyPhysicalMonitors")
	getVCPFeature           = dxva2.NewProc("GetVCPFeatureAndVCPFeatureReply")
	setVCPFeature           = dxva2.NewProc("SetVCPFeature")
)

type monitorInfo struct {
	size          uint32
	monitor, work [4]int32
	flags         uint32
	device        [32]uint16
}

type displayDevice struct {
	size   uint32
	name   [32]uint16
	text   [128]uint16
	flags  uint32
	id     [128]uint16
	regkey [128]uint16
}

type physicalMonitor struct {
	handle      windows.Handle
	description [128]uint16
}

var (
	enumMu    sync.Mutex
	enumFound []uintptr
	enumBack  = syscall.NewCallback(func(monitor, dc, rect, data uintptr) uintptr {
		enumFound = append(enumFound, monitor)
		return 1
	})
)

// screens calls `body` with each screen in use, its name (\\.\DISPLAY1) and the interface path of the monitor that shows it.
func screens(body func(hmonitor uintptr, name, path string)) {
	enumMu.Lock()
	enumFound = nil
	enumDisplayMonitors.Call(0, 0, enumBack, 0)
	all := enumFound
	enumMu.Unlock()
	for _, h := range all {
		info := monitorInfo{}
		info.size = uint32(unsafe.Sizeof(info))
		if ok, _, _ := getMonitorInfo.Call(h, uintptr(unsafe.Pointer(&info))); ok == 0 {
			continue
		}
		device := displayDevice{}
		device.size = uint32(unsafe.Sizeof(device))
		const interfaceName = 1
		if ok, _, _ := enumDisplayDevices.Call(uintptr(unsafe.Pointer(&info.device)), 0, uintptr(unsafe.Pointer(&device)), interfaceName); ok != 0 {
			body(h, windows.UTF16ToString(info.device[:]), windows.UTF16ToString(device.id[:]))
		}
	}
}

// List returns the monitors in use.
func List() (found []Monitor) {
	screens(func(_ uintptr, _, path string) {
		// \\?\DISPLAY#DEL41A8#5&1a2b3c&0&UID4352#{…} keeps its EDID under Enum\DISPLAY\DEL41A8\5&1a2b3c&0&UID4352.
		parts := strings.Split(path, "#")
		if len(parts) < 3 {
			return
		}
		key, err := registry.OpenKey(registry.LOCAL_MACHINE,
			`SYSTEM\CurrentControlSet\Enum\DISPLAY\`+parts[1]+`\`+parts[2]+`\Device Parameters`, registry.QUERY_VALUE)
		if err != nil {
			return
		}
		defer key.Close()
		data, _, err := key.GetBinaryValue("EDID")
		if err != nil {
			return
		}
		if m, ok := ParseEDID(data); ok {
			m.Handle = path
			found = append(found, m)
		}
	})
	return found
}

// with opens the monitor for one request.
func with(path string, body func(windows.Handle) error) error {
	err := errNoAnswer
	screens(func(h uintptr, _, p string) {
		var n uint32
		if p != path || err == nil {
			return
		}
		if ok, _, _ := countPhysicalMonitors.Call(h, uintptr(unsafe.Pointer(&n))); ok == 0 || n == 0 {
			return
		}
		all := make([]physicalMonitor, n)
		if ok, _, _ := getPhysicalMonitors.Call(h, uintptr(n), uintptr(unsafe.Pointer(&all[0]))); ok == 0 {
			return
		}
		defer destroyPhysicalMonitors.Call(uintptr(n), uintptr(unsafe.Pointer(&all[0])))
		err = body(all[0].handle)
	})
	return err
}

func getVCP(path string, code byte) (value int, err error) {
	err = with(path, func(h windows.Handle) error {
		var kind, current, most uint32
		if ok, _, _ := getVCPFeature.Call(uintptr(h), uintptr(code), uintptr(unsafe.Pointer(&kind)),
			uintptr(unsafe.Pointer(&current)), uintptr(unsafe.Pointer(&most))); ok == 0 {
			return errNoAnswer
		}
		value = int(current)
		return nil
	})
	return
}

func setVCP(path string, code byte, value int) error {
	return with(path, func(h windows.Handle) error {
		if ok, _, _ := setVCPFeature.Call(uintptr(h), uintptr(code), uintptr(value)); ok == 0 {
			return errNoAnswer
		}
		return nil
	})
}
