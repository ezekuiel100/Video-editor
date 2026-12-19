package main

import "core:os"
import "core:sync"
import "core:testing"
import "core:time"

@(test)
frame_ring_order :: proc(t: ^testing.T) {
	r, w, err := os.pipe()
	testing.expect(t, err == nil)
	if err != nil do return
	defer os.close(r)
	q := frame_ring_start(r, 2)
	defer frame_ring_close(&q)
	dst: [2]u8
	testing.expect(t, frame_ring_take(q, dst[:]) == -1)
	src: [101]u8
	for &v, i in src do v = u8(i)
	n, e := os.write(w, src[:])
	os.close(w)
	testing.expect(t, e == nil && n == len(src))
	start := time.tick_now()
	for i := 0; i <= 50; i += 1 {
		got := frame_ring_take(q, dst[:])
		for got < 0 && time.tick_since(start) < 3*time.Second {
			time.sleep(time.Millisecond)
			got = frame_ring_take(q, dst[:])
		}
		if i == 50 {
			testing.expect(t, got == 1 && dst[0] == 98, "incomplete frame discarded")
		} else {
			testing.expect(t, got == 2 && dst[0] == u8(i*2) && dst[1] == u8(i*2+1))
		}
	}
}

// Optional 2s sample with one second of red followed by one second of blue.
@(test)
frame_ring_seek :: proc(t: ^testing.T) {
	path :: #config(RING_SAMPLE, "")
	if path == "" do return
	c := Clip{path = path, name = "ring", streaming = true, dw = 640, dh = 360, vw = 640, vh = 360, dur = 2}
	c.fbuf = make([]u8, STREAM_FBYTES_MAX)
	defer delete(c.fbuf)
	defer stream_stop(&c)
	for sec in ([]f32{0, 1.2, 0}) {
		c.rsp_t = sec
		rsp_worker(&c)
		q := c.live_ring
		testing.expect(t, q != nil)
		if q == nil do return
		start := time.tick_now()
		for {
			sync.mutex_lock(&q.mu)
			full := q.count == q.slots
			sync.mutex_unlock(&q.mu)
			if full do break
			if time.tick_since(start) > 5*time.Second {
				testing.expect(t, false, "queue did not fill")
				return
			}
			time.sleep(time.Millisecond)
		}
		for i in 0..<3 {
			testing.expect(t, stream_read_raw(&c, true))
			testing.expect(t, c.fbuf[sec == 0 ? 0 : 2] > 200)
		}
	}
}
