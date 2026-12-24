package monitor

import (
	"fmt"
	"sync"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

// Windows itself only sends standard DDC/CI commands. The drivers of NVIDIA and AMD take any packet; for other graphics
// cards there's no way.

// sendPacket sends a DDC/CI packet to a monitor.
func sendPacket(path string, packet []byte) error {
	name := ""
	screens(func(_ uintptr, n, p string) {
		if p == path {
			name = n
		}
	})
	if name == "" {
		return errNoAnswer
	}
	gpuMu.Lock()
	defer gpuMu.Unlock()
	switch {
	case nvapiQuery.Find() == nil:
		if err := sendNVIDIA(name, packet); err == nil || adlCreate.Find() != nil {
			return err
		}
		return sendAMD(name, packet) // the PC has both
	case adlCreate.Find() == nil:
		return sendAMD(name, packet)
	}
	return fmt.Errorf("%w: only NVIDIA's and AMD's drivers can send this command", errNoAnswer)
}

var gpuMu sync.Mutex

// NVAPI (github.com/NVIDIA/nvapi). Its functions are looked up by number.

var nvapiQuery = windows.NewLazySystemDLL("nvapi64.dll").NewProc("nvapi_QueryInterface")

const (
	nvInitialize   = 0x0150E828
	nvGetDisplayID = 0xAE457190 // NvAPI_DISP_GetDisplayIdByDisplayName
	nvGetGPU       = 0x9EA74659 // NvAPI_SYS_GetPhysicalGpuFromDisplayId
	nvWrite        = 0xE812EB07 // NvAPI_I2CWrite
)

// nvPacket is NV_I2C_INFO_V3.
type nvPacket struct {
	version, displayID uint32
	isDDC, address     byte
	register           *byte
	registerSize       uint32
	data               *byte
	size, speed, kHz   uint32
	port               byte
	hasPort            uint32
}

// The drivers write into the variables that these pointers are to, and AMD's calls back into Go meanwhile, which can move the
// stack. So the variables have to be on the heap, which the line above each of these functions does.

//go:uintptrescapes
func nvCall(function uint32, args ...uintptr) error {
	f, _, _ := nvapiQuery.Call(uintptr(function))
	if f == 0 {
		return fmt.Errorf("NVAPI doesn't have %#x", function)
	}
	if r, _, _ := syscall.SyscallN(f, args...); int32(r) != 0 {
		return fmt.Errorf("NVAPI %#x: error %d", function, int32(r))
	}
	return nil
}

func sendNVIDIA(screen string, packet []byte) error {
	if err := nvCall(nvInitialize); err != nil {
		return err
	}
	name, err := windows.BytePtrFromString(screen)
	if err != nil {
		return err
	}
	var id uint32
	if err := nvCall(nvGetDisplayID, uintptr(unsafe.Pointer(name)), uintptr(unsafe.Pointer(&id))); err != nil {
		return err
	}
	var gpu uintptr
	if err := nvCall(nvGetGPU, uintptr(id), uintptr(unsafe.Pointer(&gpu))); err != nil {
		return err
	}
	const deprecated, at100kHz = 0xFFFF, 4
	p := nvPacket{displayID: id, isDDC: 1, address: 0x37 << 1, register: &packet[0], registerSize: 1,
		data: &packet[1], size: uint32(len(packet) - 1), speed: deprecated, kHz: at100kHz}
	p.version = uint32(unsafe.Sizeof(p)) | 3<<16
	return nvCall(nvWrite, gpu, uintptr(unsafe.Pointer(&p)))
}

// ADL (github.com/GPUOpen-LibrariesAndSDKs/display-library).

var (
	adl            = windows.NewLazySystemDLL("atiadlxx.dll")
	adlCreate      = adl.NewProc("ADL2_Main_Control_Create")
	adlDestroy     = adl.NewProc("ADL2_Main_Control_Destroy")
	adlCount       = adl.NewProc("ADL2_Adapter_NumberOfAdapters_Get")
	adlAdapters    = adl.NewProc("ADL2_Adapter_AdapterInfo_Get")
	adlDisplays    = adl.NewProc("ADL2_Display_DisplayInfo_Get")
	adlBlockAccess = adl.NewProc("ADL2_Display_DDCBlockAccess_Get")
	// ADL gets the memory for its answers here.
	adlAlloc = syscall.NewCallback(func(size int32) uintptr {
		p, _ := windows.LocalAlloc(windows.LPTR, uint32(size))
		return p
	})
)

type adlAdapter struct {
	size, index                    int32
	udid                           [256]byte
	bus, device, function, vendor  int32
	name, screen                   [256]byte
	present, exists                int32
	driverPath, driverPathExt, pnp [256]byte
	osIndex                        int32
}

type adlDisplay struct {
	index, physicalIndex, adapter, physicalAdapter int32
	controller                                     int32
	name, maker                                    [256]byte
	kind, output, connector, mask, value           int32
}

//go:uintptrescapes
func adlCall(proc *windows.LazyProc, args ...uintptr) error {
	if err := proc.Find(); err != nil {
		return err
	}
	// Above 0 are successes with a remark.
	if r, _, _ := proc.Call(args...); int32(r) < 0 {
		return fmt.Errorf("%s: error %d", proc.Name, int32(r))
	}
	return nil
}

func sendAMD(screen string, packet []byte) error {
	var context uintptr
	if err := adlCall(adlCreate, adlAlloc, 1, uintptr(unsafe.Pointer(&context))); err != nil {
		return err
	}
	defer adlDestroy.Call(context)
	var n int32
	if err := adlCall(adlCount, context, uintptr(unsafe.Pointer(&n))); err != nil {
		return err
	}
	if n <= 0 {
		return errNoAnswer
	}
	adapters := make([]adlAdapter, n)
	size := uintptr(n) * unsafe.Sizeof(adapters[0])
	if err := adlCall(adlAdapters, context, uintptr(unsafe.Pointer(&adapters[0])), size); err != nil {
		return err
	}
	// It wants the address first, which other ways send by themselves.
	packet = append([]byte{0x37 << 1}, packet...)
	err := errNoAnswer
	for _, a := range adapters {
		if a.present == 0 || windows.ByteSliceToString(a.screen[:]) != screen {
			continue
		}
		var count int32
		var list *adlDisplay
		if e := adlCall(adlDisplays, context, uintptr(a.index), uintptr(unsafe.Pointer(&count)), uintptr(unsafe.Pointer(&list)), 0); e != nil {
			err = e
			continue
		}
		if list == nil {
			continue
		}
		for _, d := range unsafe.Slice(list, count) {
			const connected, mapped = 1, 2
			if d.adapter != a.index || d.value&(connected|mapped) != connected|mapped {
				continue
			}
			var received int32
			err = adlCall(adlBlockAccess, context, uintptr(a.index), uintptr(d.index), 0, 0,
				uintptr(len(packet)), uintptr(unsafe.Pointer(&packet[0])), uintptr(unsafe.Pointer(&received)), 0)
		}
		windows.LocalFree(windows.Handle(unsafe.Pointer(list)))
	}
	return err
}
