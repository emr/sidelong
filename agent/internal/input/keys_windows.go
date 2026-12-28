package input

import (
	"runtime"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

var (
	registerRawDevices = user32.NewProc("RegisterRawInputDevices")
	getRawInputData    = user32.NewProc("GetRawInputData")
	registerClass      = user32.NewProc("RegisterClassExW")
	createWindow       = user32.NewProc("CreateWindowExW")
	defWindowProc      = user32.NewProc("DefWindowProcW")
	getMessage         = user32.NewProc("GetMessageW")
	dispatchMessage    = user32.NewProc("DispatchMessageW")
	postThreadMessage  = user32.NewProc("PostThreadMessageW")
	destroyWindow      = user32.NewProc("DestroyWindow")
)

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
	keyDown = func(device uintptr) {
		path := rawName(device)
		id := w.keyboard(path)
		if d, _, _ := describePath(path); id == "" && d.Bus == "bluetooth" {
			w.refresh() // this key woke it up, and it isn't listed again yet
			id = w.keyboard(path)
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
	destroyWindow.Call(window)
	keyDown = nil
}
