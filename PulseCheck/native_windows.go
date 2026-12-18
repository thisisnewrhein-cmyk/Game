//go:build windows && amd64

package main

import (
	"encoding/binary"
	"math"
	"net"
	"path/filepath"
	"runtime"
	"syscall"
	"time"
	"unsafe"
)

var kernel = syscall.NewLazyDLL("kernel32.dll")

func systemPath() string {
	var buf [32768]uint16
	n, _, _ := kernel.NewProc("GetSystemDirectoryW").Call(uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
	if n == 0 || n >= uintptr(len(buf)) {
		return ""
	}
	return syscall.UTF16ToString(buf[:n])
}
func systemLib(file string) *syscall.LazyDLL {
	dir := systemPath()
	if dir == "" {
		panic("GetSystemDirectoryW")
	}
	return syscall.NewLazyDLL(filepath.Join(dir, file))
}

var (
	pdh        = systemLib("pdh.dll")
	openQuery  = pdh.NewProc("PdhOpenQueryW")
	addCounter = pdh.NewProc("PdhAddEnglishCounterW")
	collect    = pdh.NewProc("PdhCollectQueryData")
	getArray   = pdh.NewProc("PdhGetFormattedCounterArrayW")
	getValue   = pdh.NewProc("PdhGetFormattedCounterValue")
	closeQuery = pdh.NewProc("PdhCloseQuery")
)
var paths = map[string]string{
	"cpu":     `\Processor(*)\% Processor Time`,
	"dpc":     `\Processor(*)\% DPC Time`,
	"isr":     `\Processor(*)\% Interrupt Time`,
	"queue":   `\System\Processor Queue Length`,
	"freq":    `\Processor Information(_Total)\Processor Frequency`,
	"perf":    `\Processor Information(_Total)\% Processor Performance`,
	"avail":   `\Memory\Available MBytes`,
	"pages":   `\Memory\Pages Input/sec`,
	"pool":    `\Memory\Pool Nonpaged Bytes`,
	"commit":  `\Memory\% Committed Bytes In Use`,
	"lat":     `\PhysicalDisk(*)\Avg. Disk sec/Transfer`,
	"idle":    `\PhysicalDisk(*)\% Idle Time`,
	"dq":      `\PhysicalDisk(*)\Current Disk Queue Length`,
	"read":    `\PhysicalDisk(_Total)\Disk Read Bytes/sec`,
	"write":   `\PhysicalDisk(_Total)\Disk Write Bytes/sec`,
	"engine":  `\GPU Engine(*)\Utilization Percentage`,
	"working": `\Process(*)\Working Set`,
	"procCPU": `\Process(*)\% Processor Time`,
	"io":      `\Process(*)\IO Data Bytes/sec`,
	"handles": `\Process(*)\Handle Count`,
	"down":    `\Network Interface(*)\Bytes Received/sec`,
	"up":      `\Network Interface(*)\Bytes Sent/sec`,
	"rxErr":   `\Network Interface(*)\Packets Received Errors`,
	"txErr":   `\Network Interface(*)\Packets Outbound Errors`,
	"rxDrop":  `\Network Interface(*)\Packets Received Discarded`,
	"txDrop":  `\Network Interface(*)\Packets Outbound Discarded`,
}

type query struct {
	handle uintptr
	h      map[string]uintptr
}

func newQuery() *query {
	q := &query{h: map[string]uintptr{}}
	for _, p := range []*syscall.LazyProc{openQuery, addCounter, collect, getArray, getValue, closeQuery} {
		if p.Find() != nil {
			return q
		}
	}
	r, _, _ := openQuery.Call(0, 0, uintptr(unsafe.Pointer(&q.handle)))
	if r != 0 {
		return q
	}
	for k, path := range paths {
		name, _ := syscall.UTF16PtrFromString(path)
		var c uintptr
		r, _, _ := addCounter.Call(q.handle, uintptr(unsafe.Pointer(name)), 0, uintptr(unsafe.Pointer(&c)))
		if r == 0 {
			q.h[k] = c
		}
	}
	collect.Call(q.handle)
	return q
}
func (q *query) close() {
	if q.handle != 0 {
		closeQuery.Call(q.handle)
	}
}

type pdhValue struct {
	Status uint32
	_      uint32
	V      float64
}

func (p pdhValue) valid() bool {
	return p.Status <= 1 && p.V >= 0 && !math.IsNaN(p.V) && !math.IsInf(p.V, 0)
}

type pdhItem struct {
	Name  *uint16
	Value pdhValue
}

const flags = 0x200 | 0x8000 // DOUBLE, NOCAP100 (process load spans all processors)
func array(c uintptr) map[string]float64 {
	var size, count uint32
	r, _, _ := getArray.Call(c, flags, uintptr(unsafe.Pointer(&size)), uintptr(unsafe.Pointer(&count)), 0)
	if uint32(r) != 0x800007d2 || size == 0 || size > 32<<20 {
		return nil
	}
	buf := make([]byte, size)
	r, _, _ = getArray.Call(c, flags, uintptr(unsafe.Pointer(&size)), uintptr(unsafe.Pointer(&count)), uintptr(unsafe.Pointer(&buf[0])))
	if r != 0 || uintptr(count)*unsafe.Sizeof(pdhItem{}) > uintptr(len(buf)) {
		return nil
	}
	start := uintptr(unsafe.Pointer(&buf[0]))
	end := start + uintptr(len(buf))
	out := map[string]float64{}
	for _, p := range unsafe.Slice((*pdhItem)(unsafe.Pointer(&buf[0])), int(count)) {
		ptr := uintptr(unsafe.Pointer(p.Name))
		if ptr < start || ptr >= end || !p.Value.valid() {
			continue
		}
		name := syscall.UTF16ToString(unsafe.Slice(p.Name, min(2048, (end-ptr)/2)))
		out[name] = p.Value.V
	}
	runtime.KeepAlive(buf)
	return out
}
func (q *query) read() counters {
	v := counters{}
	if q.handle == 0 {
		return v
	}
	if r, _, _ := collect.Call(q.handle); r != 0 {
		return v
	}
	for k, c := range q.h {
		switch k {
		case "queue", "freq", "perf", "avail", "pages", "pool", "commit", "read", "write":
			var x pdhValue
			if r, _, _ := getValue.Call(c, flags, 0, uintptr(unsafe.Pointer(&x))); r == 0 && x.valid() {
				v[k] = map[string]float64{"": x.V}
			}
		default:
			v[k] = array(c)
		}
	}
	return v
}

var (
	openMap    = kernel.NewProc("OpenFileMappingW")
	readMemory = kernel.NewProc("ReadProcessMemory")
)

// Copy only the public HWiNFO mapping in our own address space. A failed
// mapping or stale/partial header yields no sensor claims.
func readHW() map[string]float64 {
	name, _ := syscall.UTF16PtrFromString(`Global\HWiNFO_SENS_SM2`)
	handle, _, _ := openMap.Call(4, 0, uintptr(unsafe.Pointer(name)))
	if handle == 0 {
		return nil
	}
	h := syscall.Handle(handle)
	defer syscall.CloseHandle(h)
	read := func(n int) []byte {
		addr, err := syscall.MapViewOfFile(h, 4, 0, 0, uintptr(n))
		if err != nil {
			return nil
		}
		defer syscall.UnmapViewOfFile(addr)
		b := make([]byte, n)
		self, _ := syscall.GetCurrentProcess()
		var got uintptr
		ok, _, _ := readMemory.Call(uintptr(self), addr, uintptr(unsafe.Pointer(&b[0])), uintptr(n), uintptr(unsafe.Pointer(&got)))
		if ok == 0 || got != uintptr(n) {
			return nil
		}
		return b
	}
	header := read(44)
	if header == nil {
		return nil
	}
	u := func(i int) uint64 { return uint64(binary.LittleEndian.Uint32(header[i:])) }
	n := max(u(20)+u(24)*u(28), u(32)+u(36)*u(40))
	if n < 44 || n > 16<<20 {
		return nil
	}
	return hwInfo(read(int(n)), time.Now().Unix())
}

// Read NVIDIA telemetry directly from the installed driver, without subprocesses.
type nvidia struct {
	shutdown, util, mem, temp *syscall.LazyProc
	devices                   []uintptr
}

func nvInit() *nvidia {
	dll := systemLib("nvml.dll")
	init := dll.NewProc("nvmlInit_v2")
	count := dll.NewProc("nvmlDeviceGetCount_v2")
	device := dll.NewProc("nvmlDeviceGetHandleByIndex_v2")
	nv := &nvidia{dll.NewProc("nvmlShutdown"), dll.NewProc("nvmlDeviceGetUtilizationRates"), dll.NewProc("nvmlDeviceGetMemoryInfo"), dll.NewProc("nvmlDeviceGetTemperature"), nil}
	for _, proc := range []*syscall.LazyProc{init, count, device, nv.shutdown, nv.util, nv.mem, nv.temp} {
		if proc.Find() != nil {
			return nil
		}
	}
	if r, _, _ := init.Call(); r != 0 {
		return nil
	}
	var n uint32
	if r, _, _ := count.Call(uintptr(unsafe.Pointer(&n))); r == 0 {
		for i := 0; i < min(16, int(n)); i++ {
			var d uintptr
			if r, _, _ := device.Call(uintptr(i), uintptr(unsafe.Pointer(&d))); r == 0 {
				nv.devices = append(nv.devices, d)
			}
		}
	}
	return nv
}
func (n *nvidia) sample(v map[string]float64) {
	if n == nil {
		return
	}
	for _, d := range n.devices {
		var temp uint32
		var mem [3]uint64
		var load [2]uint32
		if r, _, _ := n.temp.Call(d, 0, uintptr(unsafe.Pointer(&temp))); r == 0 && temp > 0 && temp < 130 {
			maximum(v, "gTemp", float64(temp))
		}
		if r, _, _ := n.util.Call(d, uintptr(unsafe.Pointer(&load))); r == 0 && load[0] <= 100 {
			maximum(v, "gpu", float64(load[0]))
		}
		if r, _, _ := n.mem.Call(d, uintptr(unsafe.Pointer(&mem))); r == 0 && mem[0] > 0 && mem[2] <= mem[0] {
			maximum(v, "vram", 100*float64(mem[2])/float64(mem[0]))
		}
	}
}
func ping(ip string) (float64, bool) {
	dst := net.ParseIP(ip).To4()
	if dst == nil {
		return 0, false
	}
	lib := systemLib("iphlpapi.dll")
	open := lib.NewProc("IcmpCreateFile")
	closeFunc := lib.NewProc("IcmpCloseHandle")
	send := lib.NewProc("IcmpSendEcho")
	if open.Find() != nil || closeFunc.Find() != nil || send.Find() != nil {
		return 0, false
	}
	h, _, _ := open.Call()
	if h == ^uintptr(0) || h == 0 {
		return 0, false
	}
	defer closeFunc.Call(h)
	var reply [256]byte
	n, _, _ := send.Call(h, uintptr(binary.LittleEndian.Uint32(dst)), 0, 0, 0, uintptr(unsafe.Pointer(&reply[0])), uintptr(len(reply)), 350)
	if n == 0 || binary.LittleEndian.Uint32(reply[4:]) != 0 {
		return 0, false
	}
	return float64(binary.LittleEndian.Uint32(reply[8:])), true
}
