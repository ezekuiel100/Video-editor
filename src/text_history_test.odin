package main

// CPU somente; como os outros testes de timeline, requer ODIN_TEST_THREADS=1.
// Fontes de texto não decodificam frames nem possuem áudio, textura ou paths.
import "core:testing"
import "core:fmt"
import rl "vendor:raylib"

// t_reset abandona os globais: liberar tudo ainda dentro do alocador deste teste.
// Nunca usar clip_close aqui (ele também remove arquivos e recursos de mídia).
th_cleanup :: proc() {
	history_clear()
	cue_edit_reset(); modal = .None; caps_edit_si = -1; txt_edit = false
	for i in 0 ..< nclips {
		c := &clips[i]
		if !c.is_text do continue
		caps_free(c)
		delete(c.text); c.text = ""
		delete(c.name); c.name = ""
	}
	if toast_msg != nil { delete(toast_msg); toast_msg = nil }
}

th_caps :: proc() -> int {
	return new_caps_clip([]CapCue{{1, 3, "primeira"}, {4, 6, "segunda"}}, 0.05, rl.WHITE, 10)
}

// Muda todos os campos editáveis do estilo, inclusive os usados por legendas.
th_change_style :: proc(c: ^Clip) {
	c.is_caps = true; c.dur = 17; c.text_size = 0.08
	c.text_color = {12, 34, 56, 178}; c.text_font = 3
	c.cap_preset = .Marker; c.cap_stroke = 0.13; c.cap_box = 0.67
	c.cap_box_col = {210, 180, 90, 123}; c.cap_upper = true
}

@(test)
text_history_title_content_and_all_style_fields :: proc(t: ^testing.T) {
	t_reset(); defer th_cleanup()
	src := new_text_clip("Título original", 0.05, rl.WHITE)
	if !testing.expect(t, src >= 0) do return
	c := &clips[src]
	before := text_history_style(src)
	history_baseline()
	set_text_clip(c, "Título revisado")
	th_change_style(c)
	after := text_history_style(src)
	history_tick()
	testing.expect(t, undo_top == 1 && redo_top == 0)
	history_tick()
	testing.expect(t, undo_top == 1, "estado idêntico não cria outro passo")
	do_undo()
	testing.expect(t, c.text == "Título original" && text_history_style(src) == before,
		"undo restaura conteúdo, tipo, duração, tamanho, cores, fonte e todos os parâmetros de legenda")
	testing.expect(t, undo_top == 0 && redo_top == 1)
	do_redo()
	testing.expect(t, c.text == "Título revisado" && text_history_style(src) == after)
	testing.expect(t, undo_top == 1 && redo_top == 0)
}

@(test)
text_history_typing_freezes_and_undo_flushes_pending :: proc(t: ^testing.T) {
	t_reset(); defer th_cleanup()
	src := new_text_clip("antes", 0.05, rl.WHITE)
	if !testing.expect(t, src >= 0) do return
	c := &clips[src]
	history_baseline()
	txt_edit = true
	for body in ([]string{"d", "di", "digitado"}) {
		set_text_clip(c, body)
		history_tick()
		testing.expect(t, undo_top == 0 && committed.texts[0].text == "antes",
			"digitação mantém baseline e pilha congelados")
	}
	do_undo() // sem perder o foco nem chamar history_tick manualmente antes
	testing.expect(t, !txt_edit && c.text == "antes")
	testing.expect(t, undo_top == 0 && redo_top == 1, "toda a digitação é um passo")
	do_redo()
	testing.expect(t, c.text == "digitado" && undo_top == 1 && redo_top == 0)
	// Redo também precisa encerrar uma edição nova e invalidar o ramo antigo.
	do_undo()
	txt_edit = true; set_text_clip(c, "outro ramo")
	do_redo()
	testing.expect(t, !txt_edit && c.text == "outro ramo" && redo_top == 0 && undo_top == 1,
		"redo assenta edição pendente antes de tentar refazer")
	do_undo()
	testing.expect(t, c.text == "antes")
	do_redo()
	testing.expect(t, c.text == "outro ramo")
}

@(test)
text_history_cue_edit_insert_delete_timing_and_style :: proc(t: ^testing.T) {
	t_reset(); defer th_cleanup()
	src := th_caps()
	if !testing.expect(t, src >= 0) do return
	c := &clips[src]
	before := text_history_style(src)
	history_baseline()
	testing.expect(t, caps_set_text(c, 0, "  revisada  "))
	c.caps[0].t0 = 0.5; c.caps[0].t1 = 3.5
	th_change_style(c)
	after := text_history_style(src)
	history_tick()
	testing.expect(t, c.text == "revisada", "rótulo acompanha edição da primeira fala")
	testing.expect(t, caps_insert(c, 0, 0.4, "inserida") == 0)
	history_tick()
	testing.expect(t, c.text == "inserida" && len(c.caps) == 3)
	testing.expect(t, caps_delete_at(c, 0))
	history_tick()
	testing.expect(t, c.text == "revisada" && undo_top == 3)
	do_undo()
	if !testing.expect(t, len(c.caps) == 3) do return
	testing.expect(t, c.text == "inserida" && c.caps[0] == CapCue{0, 0.4, "inserida"})
	do_undo()
	if !testing.expect(t, len(c.caps) == 2) do return
	testing.expect(t, c.text == "revisada" && c.caps[0] == CapCue{0.5, 3.5, "revisada"})
	testing.expect(t, text_history_style(src) == after)
	do_undo()
	testing.expect(t, c.text == "primeira" && c.caps[0] == CapCue{1, 3, "primeira"})
	testing.expect(t, c.caps[1] == CapCue{4, 6, "segunda"} && text_history_style(src) == before)
	do_redo(); do_redo(); do_redo()
	testing.expect(t, len(c.caps) == 2 && c.text == "revisada")
	testing.expect(t, c.caps[0] == CapCue{0.5, 3.5, "revisada"} && text_history_style(src) == after)
	// Apagar a última fala precisa manter o fallback do rótulo também no histórico.
	caps_delete_at(c, 1); caps_delete_at(c, 0); history_tick()
	testing.expect(t, c.is_caps && len(c.caps) == 0 && c.text == "Legendas")
	do_undo()
	testing.expect(t, len(c.caps) == 2 && c.text == "revisada")
	do_redo()
	testing.expect(t, c.is_caps && len(c.caps) == 0 && c.text == "Legendas")
}

@(test)
text_history_snapshots_own_independent_text_and_cues :: proc(t: ^testing.T) {
	t_reset(); defer th_cleanup()
	src := th_caps()
	if !testing.expect(t, src >= 0) do return
	c := &clips[src]
	a := snap_now(); defer snap_free(&a)
	b := snap_now(); defer snap_free(&b)
	if !testing.expect(t, len(a.texts) == 1 && len(b.texts) == 1) do return
	testing.expect(t, raw_data(a.texts[0].text) != raw_data(c.text))
	testing.expect(t, raw_data(a.texts[0].text) != raw_data(b.texts[0].text))
	testing.expect(t, raw_data(a.texts[0].cues) != raw_data(c.caps))
	for q, i in a.texts[0].cues {
		testing.expect(t, raw_data(q.text) != raw_data(c.caps[i].text))
		testing.expect(t, raw_data(q.text) != raw_data(b.texts[0].cues[i].text))
	}
	caps_set_text(c, 0, "ao vivo"); c.caps[1].t1 = 9
	caps_insert(c, 7, 8, "nova")
	testing.expect(t, !snap_eq(a) && a.texts[0].text == "primeira")
	testing.expect(t, a.texts[0].cues[1] == CapCue{4, 6, "segunda"})
	snap_apply(a)
	testing.expect(t, snap_eq(a) && snap_eq(b))
	testing.expect(t, raw_data(c.text) != raw_data(a.texts[0].text))
	testing.expect(t, raw_data(c.caps[0].text) != raw_data(a.texts[0].cues[0].text))
	// Aplicar não transfere ownership: liberar o snapshot não pode invalidar o live.
	snap_free(&a)
	testing.expect(t, a.texts == nil && c.text == "primeira" && c.caps[1].text == "segunda")
	caps_set_text(c, 1, "mudou depois de aplicar")
	testing.expect(t, b.texts[0].cues[1].text == "segunda")
	snap_apply(b); snap_free(&b)
	testing.expect(t, c.caps[1].text == "segunda" && b.texts == nil)
}

@(test)
text_history_caps_modal_commit_and_pending_undo :: proc(t: ^testing.T) {
	t_reset(); defer th_cleanup()
	src := th_caps()
	if !testing.expect(t, src >= 0) do return
	c := &clips[src]
	// clip_frame retorna imediatamente para texto; segmento fora do playhead também.
	caps_edit_si = add_seg(src, 10, 0, 10, 2)
	modal = .Caps
	history_baseline()
	cue_begin(&c.caps, c, 0)
	tf_set(&tf_cue, "modal concluído")
	history_tick()
	testing.expect(t, cue_focus && undo_top == 0 && c.text == "primeira")
	cue_commit_active()
	testing.expect(t, !cue_focus && cue_edit == -1 && c.text == "modal concluído" && undo_top == 1)
	do_undo()
	testing.expect(t, modal == .Caps && c.text == "primeira")
	do_redo()
	testing.expect(t, c.text == "modal concluído")
	cue_begin(&c.caps, c, 0); tf_set(&tf_cue, "pendente")
	do_undo() // history_finish_text_edit precisa salvar o buffer antes de desfazer
	testing.expect(t, !cue_focus && cue_edit == -1 && c.text == "modal concluído")
	testing.expect(t, undo_top == 1 && redo_top == 1)
	do_redo()
	testing.expect(t, c.text == "pendente" && c.caps[0].text == "pendente")
	// Buffer vazio apaga a fala, mas undo recupera texto e tempos.
	cue_begin(&c.caps, c, 0); tf_set(&tf_cue, "  ")
	do_undo()
	testing.expect(t, len(c.caps) == 2 && c.text == "pendente")
	do_redo()
	testing.expect(t, len(c.caps) == 1 && c.text == "segunda")
}

@(test)
text_history_overflow_redo_invalidation_and_clear :: proc(t: ^testing.T) {
	t_reset(); defer th_cleanup()
	src := new_text_clip("edição 0", 0.05, rl.WHITE)
	if !testing.expect(t, src >= 0) do return
	c := &clips[src]
	history_baseline()
	for i in 1 ..= MAX_UNDO + 7 {
		body := fmt.aprintf("edição %d", i)
		set_text_clip(c, body); delete(body)
		history_tick()
	}
	testing.expect(t, undo_top == MAX_UNDO, "overflow descarta e libera os estados mais antigos")
	for _ in 0 ..< MAX_UNDO do do_undo()
	testing.expect(t, c.text == "edição 7" && undo_top == 0 && redo_top == MAX_UNDO)
	do_undo()
	testing.expect(t, c.text == "edição 7", "não há undo além da capacidade")
	for _ in 0 ..< MAX_UNDO do do_redo()
	testing.expect(t, c.text == "edição 107" && undo_top == MAX_UNDO && redo_top == 0)
	do_undo(); do_undo()
	set_text_clip(c, "ramo novo"); history_tick()
	testing.expect(t, redo_top == 0 && c.text == "ramo novo")
	do_redo()
	testing.expect(t, c.text == "ramo novo", "editar após undo invalida o redo")
	// Deixar ambas as pilhas com ownership para testar a limpeza completa.
	do_undo()
	testing.expect(t, undo_top > 0 && redo_top > 0)
	history_clear()
	testing.expect(t, undo_top == 0 && redo_top == 0 && !committed_ok && committed.texts == nil)
	for i in 0 ..< MAX_UNDO {
		testing.expect(t, undo_stack[i].texts == nil && redo_stack[i].texts == nil)
	}
	history_clear() // limpeza idempotente
	history_tick()
	testing.expect(t, committed_ok && undo_top == 0 && redo_top == 0,
		"primeiro tick depois de limpar apenas estabelece baseline")
}

@(test)
text_history_recycled_slot_identity_is_not_applied :: proc(t: ^testing.T) {
	t_reset(); defer th_cleanup()
	src := th_caps()
	if !testing.expect(t, src >= 0) do return
	c := &clips[src]
	s := text_history_capture(); defer text_history_free(&s)
	// Simula identidade nova sem clip_close (nenhum path de teste pode ser removido).
	c.aid += 1
	caps_set_text(c, 0, "outra fonte"); c.text_size = 0.09
	current := text_history_style(src)
	testing.expect(t, !text_history_matches(s[:]))
	text_history_apply(s[:])
	testing.expect(t, c.text == "outra fonte" && c.caps[0].text == "outra fonte")
	testing.expect(t, text_history_style(src) == current, "slot igual com aid diferente não recebe snapshot")
}

@(test)
text_history_shared_source_captured_once_and_restored_for_both_segments :: proc(t: ^testing.T) {
	t_reset(); defer th_cleanup()
	src := new_text_clip("compartilhado", 0.05, rl.WHITE)
	if !testing.expect(t, src >= 0) do return
	left := add_seg(src, 10, 0, 4, 1)
	right := add_seg(src, 14, 4, 4, 1)
	history_baseline()
	testing.expect(t, len(committed.texts) == 1, "snapshot é por fonte, não por segmento")
	seg_src(left).text_size = 0.08
	seg_src(left).cap_box = 0.75
	history_tick()
	testing.expect(t, undo_top == 1 && len(committed.texts) == 1 && len(undo_stack[0].texts) == 1)
	testing.expect(t, seg_src(right).text_size == 0.08 && seg_src(right).cap_box == 0.75)
	do_undo()
	testing.expect(t, seg_src(left) == seg_src(right) && seg_src(left).text_size == 0.05)
	testing.expect(t, seg_src(right).cap_box == 0 && nsegs == 2)
	do_redo()
	testing.expect(t, seg_src(left).text_size == 0.08 && seg_src(right).cap_box == 0.75)
	testing.expect(t, segs[left].start == 10 && segs[right].start == 14 && nsegs == 2)
}

@(test)
title_insert_preserves_settings :: proc(t: ^testing.T) {
	t_reset(); defer th_cleanup()
	old_tab := st.active_tab
	defer st.active_tab = old_tab
	add_text("Meu título", 0.16, rl.YELLOW, 3, 0.65)
	if !testing.expect(t, nsegs == 1 && selected == 0) do return
	c := seg_src(selected)
	testing.expect(t, c.text == "Meu título" && c.text_color == rl.YELLOW && c.text_font == 3)
	testing.expect(t, t_feq(c.text_size, 0.16) && t_feq(segs[selected].opacity, 0.65))
	begin_title_draft()
	testing.expect(t, selected == -1 && nsegs == 1 && c.text == "Meu título")
}

@(test)
title_add_while_selected :: proc(t: ^testing.T) {
	t_reset(); defer th_cleanup()
	st.playhead = 2
	add_text("Primeiro", 0.10, rl.YELLOW, 3, 0.65)
	first := selected
	add_another_title()
	if !testing.expect(t, nsegs == 2 && selected == 1) do return
	testing.expect(t, segs[first].src != segs[selected].src && segs[first].track != segs[selected].track)
	testing.expect(t, segs[first].py != segs[selected].py && segs[selected].start == 2)
	testing.expect(t, seg_src(selected).text_color == rl.YELLOW && seg_src(selected).text_font == 3 && t_feq(segs[selected].opacity, 0.65))
	set_text_clip(seg_src(selected), "Segundo")
	testing.expect(t, seg_src(first).text == "Primeiro")
	track_locked[0] = true
	add_another_title()
	testing.expect(t, nsegs == 3 && g_nv == 4 && segs[selected].track == 3 && segs[selected].start == 2)
}
