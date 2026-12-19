package main

import "core:os"
import "core:testing"

@(test)
project_empty_title_roundtrip :: proc(t: ^testing.T) {
	t_reset()
	defer th_cleanup()
	defer clear_proj_path()
	nclips = 0
	for title in ([]string{"", "  "}) {
		slot := new_text_clip(title, 0.05, {255, 255, 255, 255})
		clips[slot].text_font = 3
	}
	path := "project_empty_title_roundtrip.ovp"
	defer os.remove(path)
	saved := save_project_text()
	if !testing.expect(t, os.write_entire_file(path, transmute([]u8)saved) == nil && load_project(path)) do return
	testing.expect(t, nclips == 2 && clips[0].text == "" && clips[1].text == "  ")
	testing.expect(t, clips[0].text_font == 3 && clips[1].text_font == 3)
}
