package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

// build-av1-preview.ps1 publishes the source marker only after encoding.
// Always use the original for audio, effects analysis, project saves and export.
preview_cache_find :: proc(c: ^Clip) -> string {
	if c.vcodec != "av1" || c.vw <= 0 || c.vw*9 != c.vh*16 do return ""
	tmp := os.get_env("TEMP", context.temp_allocator)
	if tmp == "" do return ""
	fi, err := os.stat(c.path, context.temp_allocator)
	if err != nil do return ""
	stamp := time.time_to_unix_nano(fi.modification_time) / 100
	path := fmt.tprintf("%s/odin_preview_v1_%d_%d.mp4", tmp, fi.size, stamp)
	if !os.exists(path) do return ""
	marker, e := os.read_entire_file(fmt.tprintf("%s.source", path), context.temp_allocator)
	if e != nil do return ""
	src, _ := strings.replace_all(c.path, "/", "\\", context.temp_allocator)
	if !strings.equal_fold(src, string(marker)) do return ""
	return strings.clone(path)
}
