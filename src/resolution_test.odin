package main

import "core:testing"

@(test)
resolution_choice :: proc(t: ^testing.T) {
	t_reset()
	old_auto := ar_auto
	defer ar_auto = old_auto
	ar_auto = false // projeto configurado manualmente
	defer history_clear()
	defer { if toast_msg != nil { delete(toast_msg); toast_msg = nil } }
	defer set_proj_res(1920, 1080)
	defer { keep_resolution = false; resolution_count = 0; modal = .None }
	set_proj_res(1920, 1080)
	history_baseline()
	c := &clips[0]
	c.vw, c.vh = 1920, 1080
	queue_resolution(c)
	c.vw, c.vh = 1080, 1920
	c.is_img = true
	queue_resolution(c)
	c.is_img = false
	testing.expect(t, resolution_count == 0)
	bin_add_to_timeline(0)
	history_tick()
	show_next_resolution()
	testing.expect(t, modal == .ResolveVideo && proj_w == 1920)
	resolve_video(false, false)
	testing.expect(t, proj_w == 1920 && nsegs == 1)
	queue_resolution(c)
	queue_resolution(c)
	testing.expect(t, resolution_count == 1)
	show_next_resolution()
	resolve_video(true, true)
	testing.expect(t, proj_w == 1080 && proj_h == 1920 && keep_resolution)
	c.vw, c.vh = 1280, 720
	queue_resolution(c)
	testing.expect(t, resolution_count == 0)
	do_undo()
	testing.expect(t, proj_w == 1920 && proj_h == 1080 && !keep_resolution && nsegs == 1)
	do_redo()
	testing.expect(t, proj_w == 1080 && keep_resolution)
}

@(test)
first_video_resolution :: proc(t: ^testing.T) {
	t_reset()
	defer history_clear()
	defer { if toast_msg != nil { delete(toast_msg); toast_msg = nil } }
	old_auto, w, h := ar_auto, proj_w, proj_h
	defer { ar_auto = old_auto; set_proj_res(w, h); resolution_count = 0; modal = .None }
	ar_auto = true
	set_proj_res(1920, 1080)
	history_baseline()
	c := &clips[0]
	c.vw, c.vh = 3008, 1936
	c.is_img = true
	queue_resolution(c)
	c.is_img = false
	testing.expect(t, ar_auto && resolution_count == 0)
	bin_add_to_timeline(0)
	history_tick()
	show_next_resolution()
	testing.expect(t, modal == .None && !ar_auto && proj_w == 3008 && proj_h == 1936)
	do_undo()
	testing.expect(t, ar_auto && nsegs == 0 && proj_w == 1920)
	clips[1].vw, clips[1].vh = 1920, 1080
	bin_add_to_timeline(1)
	testing.expect(t, !ar_auto && resolution_count == 0)
	bin_add_to_timeline(0)
	history_tick()
	show_next_resolution()
	testing.expect(t, modal == .ResolveVideo && proj_w == 1920)
}
