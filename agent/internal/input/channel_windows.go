package input

import (
	"errors"
	"time"

	"golang.org/x/sys/windows"
)

func openFile(path string, access uint32) (windows.Handle, error) {
	p, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return 0, err
	}
	return windows.CreateFile(p, access, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE, nil, windows.OPEN_EXISTING,
		windows.FILE_FLAG_OVERLAPPED, 0)
}

var errTimeout = errors.New("timeout")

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
		// The buffer is in use until it's really cancelled. Or it was done just before.
		if windows.GetOverlappedResult(c.handle, o, &n, true) == nil {
			return n, nil
		}
		return 0, errTimeout
	}
	err = windows.GetOverlappedResult(c.handle, o, &n, false)
	return n, err
}
