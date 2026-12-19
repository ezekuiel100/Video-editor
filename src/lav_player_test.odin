package main

import "core:os"
import rl "vendor:raylib"
import "core:log"
import "core:testing"
import "core:time"

@(test)
lav_player_cache :: proc(t: ^testing.T) {
	p := LavPlayer{slots = 4, size = 1}
	p.data = make([]u8, 4)
	defer delete(p.data)
	lav_player_reset(&p, 20, 30)
	p.labels[0] = 20
	p.data[0] = 42
	p.next = 22
	p.wanted = 21
	dst: [1]u8
	_, ready, _ := lav_player_take(&p, 20.0/30, 30, -1, dst[:])
	testing.expect(t, ready && dst[0] == 42 && p.version == 1)
	p.preview_ready = true
	_, ready, _ = lav_player_take(&p, 99, 30, -1, dst[:])
	testing.expect(t, !ready && p.version == 2 && !p.preview_ready)
	_, ready, _ = lav_player_take(&p, 99, 15, -1, dst[:])
	testing.expect(t, !ready && p.version == 3 && p.next == 1485)
}

// Optional 1h H.264 sample at 30fps, alternating red/blue every two seconds.
@(test)
lav_player_seeks :: proc(t: ^testing.T) {
	path :: #config(LAV_PLAYER_SAMPLE, "")
	if path == "" do return
	if !lav_init() { testing.expect(t, false, "missing DLLs"); return }
	c := Clip{path = path, name = "seek", streaming = true, dw = 640, dh = 360, vw = 640, vh = 360, dur = 3600}
	c.fbuf = make([]u8, STREAM_FBYTES_MAX)
	defer delete(c.fbuf)
	defer stream_stop(&c)
	targets := [?]f32{1, 2403, 121, 3502, 301, 214}
	for sec in targets {
		start := time.tick_now()
		stream_seek(&c, sec)
		testing.expect(t, c.live_on && c.fbuf[int(sec)%4 >= 2 ? 2 : 0] > 200)
		log.infof("pipe %.1fs %.2fms", sec, time.duration_milliseconds(time.tick_since(start)))
	}
	stream_stop(&c)
	for sec in targets {
		start := time.tick_now()
		if c.player == nil do c.player = lav_player_start(&c, sec, 30)
		for {
			stamp, ready, failed := lav_player_take(c.player, sec, 30, -1, c.fbuf)
			if failed || time.tick_since(start) > 4*time.Second {
				testing.expect(t, false, "failed to reach target")
				return
			}
			if ready && stamp == sec do break
			time.sleep(time.Millisecond)
		}
		log.infof("libav %.1fs %.2fms", sec, time.duration_milliseconds(time.tick_since(start)))
		testing.expect(t, c.fbuf[int(sec)%4 >= 2 ? 2 : 0] > 200)
	}

	// Replace in-flight requests and then play through the red/blue boundary.
	for i in 0..<20 {
		_, _, _ = lav_player_take(c.player, f32(400+i*79), 30, -1, c.fbuf)
		time.sleep(time.Millisecond)
	}
	for i in 0..<75 {
		idx := 30+i
		sec := f32(idx)/30
		start := time.tick_now()
		for {
			stamp, ready, failed := lav_player_take(c.player, sec, 30, -1, c.fbuf)
			if failed || time.tick_since(start) > 2*time.Second {
				testing.expect(t, false, "stalled after rapid seeks")
				return
			}
			if ready && stamp == sec do break
			time.sleep(time.Millisecond)
		}
		testing.expect(t, c.fbuf[idx >= 60 ? 2 : 0] > 200)
	}
}

when #config(PREVIEW_GPU_TEST, false) {
	@(test)
	lav_player_texture :: proc(t: ^testing.T) {
		path :: #config(LAV_PLAYER_SAMPLE, "")
		if path == "" do return
		if !lav_init() { testing.expect(t, false, "missing DLLs"); return }
		rl.SetConfigFlags({.WINDOW_HIDDEN})
		rl.InitWindow(16, 16, "lav playback test")
		defer { rl.CloseWindow(); rl.SetConfigFlags({}) }
		c := Clip{path = path, name = "seek", streaming = true, dw = 1280, dh = 720, vw = 640, vh = 360, dur = 3600}
		c.fbuf = make([]u8, STREAM_FBYTES_MAX)
		defer delete(c.fbuf)
		defer if c.tex_ok do rl.UnloadTexture(c.tex)
		defer stream_stop(&c)
		for sec in ([?]f32{1, 2403, 121, 3502, 301, 214}) {
			start := time.tick_now()
			for {
				clip_frame(&c, sec)
				if c.player == nil || time.tick_since(start) > 3*time.Second {
					testing.expect(t, false, "no texture")
					return
				}
				if c.tex_ok && c.tex_t == sec do break
				time.sleep(time.Millisecond)
			}
			img := rl.LoadImageFromTexture(c.tex)
			pixel := rl.GetImageColor(img, 640, 360)
			rl.UnloadImage(img)
			testing.expect(t, int(sec)%4 >= 2 ? pixel.b > 200 : pixel.r > 200)
		}
	}
}

@(test)
lav_real_play :: proc(t: ^testing.T) {
	path := os.get_env("LAV_REAL_PATH", context.temp_allocator)
	if path == "" do return
	if !lav_init() { testing.expect(t, false); return }
	dur, _, codec, vw, vh, _ := video_probe(path)
	c := Clip{path = path, name = "sample", streaming = true, dw = 1280, dh = 720, vw = vw, vh = vh, dur = dur, vcodec = codec}
	c.preview_path = preview_cache_find(&c)
	defer delete(c.preview_path)
	log.infof("proxy=%v", c.preview_path != "")
	c.fbuf = make([]u8, STREAM_FBYTES_MAX)
	defer delete(c.fbuf)
	defer stream_stop(&c)
	for sec in ([?]f32{11, 1297, 304, 2222, 3229, 151}) {
		if sec >= dur-1 do continue
		start := time.tick_now()
		if c.player == nil do c.player = lav_player_start(&c, sec, 30)
		shown := f32(-1)
		first := f64(-1)
		for {
			ms := time.duration_milliseconds(time.tick_since(start))
			target := sec + f32(ms/1000)
			stamp, ready, failed := lav_player_take(c.player, target, 30, shown, c.fbuf)
			if failed || ms > 4000 {
				log.infof("failed %.2fms shown %.3f", ms, shown)
				testing.expect(t, false)
				return
			}
			if ready {
				if first < 0 do first = ms
				shown = stamp
				if abs(target-stamp) < 0.07 {
					log.infof("t=%.1f first %.2fms synced %.2fms", sec, first, ms)
					break
				}
			}
			time.sleep(2*time.Millisecond)
		}
	}
}

when #config(PREVIEW_GPU_TEST, false) {
	@(test)
	lav_real_timeline :: proc(t: ^testing.T) {
		path := os.get_env("LAV_REAL_PATH", context.temp_allocator)
		if path == "" do return
		if !lav_init() { testing.expect(t, false); return }
		rl.SetConfigFlags({.WINDOW_HIDDEN})
		rl.InitWindow(16, 16, "timeline seek")
		defer { rl.CloseWindow(); rl.SetConfigFlags({}) }
		t_reset()
		defer t_reset()
		dur, _, codec, vw, vh, _ := video_probe(path)
		c := &clips[0]
		c^ = Clip{path = path, name = "sample", streaming = true, probed = true, dw = 1280, dh = 720, vw = vw, vh = vh, dur = dur, vcodec = codec}
		c.preview_path = preview_cache_find(c)
		defer delete(c.preview_path)
		log.infof("proxy=%v", c.preview_path != "")
		c.fbuf = make([]u8, STREAM_FBYTES_MAX)
		defer delete(c.fbuf)
		defer if c.tex_ok do rl.UnloadTexture(c.tex)
		defer stream_stop(c)
		segs[0] = Seg{src = 0, track = 0, dur = dur}
		nsegs = 1
		st.playing = true
		for sec in ([?]f32{11, 1297, 304, 2222, 3229, 151}) {
			if sec >= dur-1 do continue
			start := time.tick_now()
			seek_global(sec)
			first := f64(-1)
			for {
				ms := time.duration_milliseconds(time.tick_since(start))
				if c.player_bad || ms > 4000 {
					testing.expect(t, false, "timeline stalled")
					return
				}
				st.playhead = sec + f32(ms/1000)
				g_read_budget = READ_BUDGET
				show_playhead_frame()
				if c.tex_ok && abs(st.playhead-c.tex_t) <= 0.07 {
					if first < 0 do first = time.duration_milliseconds(time.tick_since(start))
					if ms >= first + 250 {
						log.infof("timeline %.1fs %.2fms", sec, first)
						break
					}
				}
				time.sleep(8*time.Millisecond)
			}
		}
	}
}
