package main

import "core:fmt"
import rl "vendor:raylib"

keep_resolution, remember_resolution: bool
resolution_queue: [MAX_CLIPS][2]int
resolution_count: int
resolution_target: [2]int

// Uma pergunta por resolução distinta no mesmo lote.
queue_resolution :: proc(c: ^Clip) {
	if keep_resolution || c.is_img || c.is_audio || c.is_text || c.vw < 2 || c.vh < 2 do return
	// Mesmo um primeiro vídeo em 1920 × 1080 encerra a autodetecção.
	if ar_auto {
		maybe_adopt_aspect(c)
		return
	}
	dims := [2]int{int(c.vw) &~ 1, int(c.vh) &~ 1}
	if dims[0] == proj_w && dims[1] == proj_h do return
	for d in resolution_queue[:resolution_count] do if d == dims do return
	if resolution_count < MAX_CLIPS {
		resolution_queue[resolution_count] = dims
		resolution_count += 1
	}
}

show_next_resolution :: proc() {
	if resolution_count == 0 || modal != .None || edit_in_progress() do return
	resolution_target = resolution_queue[0]
	resolution_count -= 1
	copy(resolution_queue[:resolution_count], resolution_queue[1:resolution_count+1])
	remember_resolution = false
	modal = .ResolveVideo
}

resolve_video :: proc(change, remember: bool) {
	if change do set_proj_res(resolution_target[0], resolution_target[1])
	if remember {
		keep_resolution = true
		resolution_count = 0
	}
	if change || remember do dirty = true
	modal = .None
	history_tick()
}

draw_resolution :: proc(sw, sh: f32) {
	rl.DrawRectangleRec({0,0,sw,sh}, SCRIM)
	x, y := sw/2-270, sh/2-121
	card := rl.Rectangle{x,y,540,242}
	rl.DrawRectangleRounded(card, 0.04, 8, SURFACE)
	rl.DrawRectangleRoundedLinesEx(card, 0.04, 8, 1, LINE)
	txt("Alterar a resolução do projeto?", x+24, y+20, FS_XL, TEXT)
	txt(fmt.ctprintf("Projeto atual     %d × %d", proj_w, proj_h), x+24, y+63, FS_MD, MUTED)
	txt(fmt.ctprintf("Novo vídeo       %d × %d", resolution_target[0], resolution_target[1]), x+24, y+90, FS_MD, TEXT)
	if clicked({x+24,y+125,490,46}) do remember_resolution = !remember_resolution
	box := rl.Rectangle{x+24,y+130,18,18}
	rl.DrawRectangleLinesEx(box, 1, MUTED)
	if remember_resolution do rl.DrawRectangleRec({x+28,y+134,10,10}, TEXT)
	txt("Não perguntar novamente neste projeto", x+53, y+129, FS_MD, TEXT)
	txt("Os próximos vídeos manterão a resolução escolhida.", x+53, y+153, FS_SM, MUTED)
	if ui_btn({x+24,y+188,240,36}, "Manter resolução atual", false) do resolve_video(false, remember_resolution)
	else if ui_btn({x+276,y+188,240,36}, "Alterar resolução", true) do resolve_video(true, remember_resolution)
}
