package main

import "base:intrinsics"

// Decisão pura de preparação: nenhuma chamada a áudio, thread ou ffmpeg.
// Prioridades: janelas necessárias AGORA, próxima janela, próximas entradas.
// Isso evita um prefetch de 120s bloquear outra contribuição já sob o playhead.
SPV_LOOKAHEAD :: f32(2)

spv_missing :: proc(i, ci: int) -> bool {
	e := &spv[i][ci & 1]
	k := spv_key(i, ci)
	return (!e.ok || e.key != k) && !(e.bad_key == k && e.bad_n >= SPV_TRIES)
}

spv_prepare_candidate :: proc(t: f32) -> (i, ci: int, ok: bool) {
	for idx in 0 ..< nsegs {
		if !seg_uses_spv_at(idx, t) do continue
		chunk := clamp(int((t - segs[idx].start) / SPV_CHUNK), 0, spv_nchunks(idx) - 1)
		if spv_missing(idx, chunk) do return idx, chunk, true
	}
	for idx in 0 ..< nsegs {
		if !seg_uses_spv_at(idx, t) do continue
		local := t - segs[idx].start
		next := int(local / SPV_CHUNK) + 1
		if next < spv_nchunks(idx) && local > f32(next)*SPV_CHUNK - SPV_PRE && spv_missing(idx, next) do return idx, next, true
	}
	for idx in 0 ..< nsegs {
		start := segs[idx].start
		if start <= t || start > t + SPV_LOOKAHEAD do continue
		if seg_uses_spv_at(idx, start) && spv_missing(idx, 0) do return idx, 0, true
	}
	return -1, 0, false
}

spv_prepare_preview :: proc() {
	// Não prepara durante scrub, modal, edição, preview do bin ou exportação.
	if src_preview >= 0 || modal != .None || edit_in_progress() || player_seek_drag || should_close do return
	if spv_render_idx >= 0 || audio_hush_cooling() || intrinsics.atomic_load(&export_run) do return
	if i, ci, ok := spv_prepare_candidate(st.playhead); ok do spv_request(i, ci, spv_key(i, ci))
}
