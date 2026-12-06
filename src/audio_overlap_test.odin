package main

import "core:testing"

// Somente decisões CPU: nunca chamar raylib, spv_request, spv_prepare_preview,
// audio_speed_preview ou release com os metadados falsos destes testes.
// Os globais exigem ODIN_TEST_THREADS=1, como os demais testes da timeline.
t_audio_overlap_reset :: proc() {
	t_reset()
	spv = {}
	clips[0].src_audio = true; clips[0].has_audio = true; clips[0].aid = 101
	clips[1].src_audio = true; clips[1].has_audio = true; clips[1].aid = 202
}

t_audio_candidate :: proc(t: ^testing.T, at: f32, want_i, want_ci: int) {
	i, ci, ok := spv_prepare_candidate(at)
	testing.expectf(t, ok == (want_i >= 0) && i == want_i && ci == want_ci,
		"candidate em %.3f: (%d, %d, %v), esperado (%d, %d)", at, i, ci, ok, want_i, want_ci)
}

@(test)
audio_overlap_cada_copia_contribui :: proc(t: ^testing.T) {
	t_audio_overlap_reset()
	defer spv = {}
	for count in 2 ..= 3 {
		for offset in ([]f32{0, 0.02, 20}) {
			nsegs = count
			for i in 0 ..< count {
				segs[i] = Seg{src = 0, start = 0, dur = 10, in_off = offset*f32(i), track = i, speed = 1}
			}
			play_clip = -1; st.playhead = 5
			testing.expect(t, music_owner_at(0, 5) == count-1, "antecipa master superior, mesmo pausado")
			contributions, native, rendered := 0, 0, 0
			for i in 0 ..< count {
				if audio_segment_active(i, 5) do contributions += 1
				if seg_uses_spv_at(i, 5) do rendered += 1
				else do native += 1
				testing.expect(t, seg_audio_dup_at(i, 5) == (i != count-1), "só o owner usa c.music")
			}
			testing.expect(t, contributions == count && native == 1 && rendered == count-1,
				"amix: nenhuma cópia descartada, nem idêntica nem a 20ms")
			// Promover um secundário só troca qual contribuição usa o stream nativo.
			play_clip = 0
			testing.expect(t, music_owner_at(0, 5) == 0 && !seg_uses_spv_at(0, 5), "master promovido não duplica a si mesmo")
			for i in 1 ..< count do testing.expect(t, seg_uses_spv_at(i, 5), "demais contribuições permanecem SPV")
		}
	}
}

@(test)
audio_overlap_master_obsoleto_e_mutes :: proc(t: ^testing.T) {
	t_audio_overlap_reset()
	defer spv = {}
	nsegs = 3
	for i in 0 ..< nsegs do segs[i] = Seg{src = 0, start = 0, dur = 10, track = i, speed = 1}
	play_clip = 0
	testing.expect(t, music_owner_at(0, 5) == 0, "master ativo tem precedência")
	play_clip = nsegs + 10
	testing.expect(t, music_owner_at(0, 5) == 2, "índice obsoleto ignora master")
	play_clip = 0; segs[0].start = 10
	testing.expect(t, music_owner_at(0, 5) == 2, "master fora da região é ignorado")
	segs[0].start = 0; segs[0].muted = true
	testing.expect(t, music_owner_at(0, 5) == 2 && !seg_uses_spv_at(0, 5), "master mutado não contribui")
	segs[0].muted = false; track_muted[0] = true
	testing.expect(t, music_owner_at(0, 5) == 2 && !audio_segment_active(0, 5), "track mute remove master")
	track_muted[0] = false; segs[0].speed = 2
	testing.expect(t, music_owner_at(0, 5) == 2 && seg_uses_spv_at(0, 5), "master com speed diferente usa SPV, não c.music")
	segs[0].speed = 1; play_clip = -1
	track_hidden[2] = true
	testing.expect(t, audio_segment_active(2, 5) && music_owner_at(0, 5) == 2,
		"hidden é visual: não silencia nem troca o owner")
	segs[2].muted = true
	testing.expect(t, music_owner_at(0, 5) == 1 && !seg_audio_dup_at(2, 5), "mute do topo promove próximo owner")
	track_muted[1] = true
	testing.expect(t, music_owner_at(0, 5) == 0, "mute da trilha também promove owner")
	testing.expect(t, !audio_segment_active(-1, 5) && !audio_segment_active(nsegs, 5), "índices fora dos limites")
	testing.expect(t, audio_segment_active(0, 0) && !audio_segment_active(0, 10) && !audio_segment_active(0, -0.01),
		"intervalo ativo é [start, start+dur)")
	clips[0].src_audio = false
	testing.expect(t, !audio_segment_active(0, 5) && music_owner_at(0, 5) == -1, "has_audio sozinho não prova áudio na fonte")
	clips[0].src_audio = true; clips[0].closed = true
	testing.expect(t, !audio_segment_active(0, 5), "fonte fechada não contribui")
	clips[0].closed = false; clips[0].probed = false
	testing.expect(t, !audio_segment_active(0, 5), "fonte ainda não pronta não contribui")
}

@(test)
audio_overlap_velocidades_e_fallback :: proc(t: ^testing.T) {
	t_audio_overlap_reset()
	defer spv = {}
	nsegs = 2
	segs[0] = Seg{src = 0, start = 0, dur = 10, track = 0, speed = 1}
	segs[1] = Seg{src = 0, start = 0, dur = 10, track = 1, speed = 1}
	play_clip = -1
	for speed in ([]f32{0.25, 0.5, 2, 4}) {
		segs[1].speed = speed
		testing.expect(t, music_owner_at(0, 5) == 0 && !seg_audio_dup_at(1, 5) && seg_uses_spv_at(1, 5),
			"topo acelerado/desacelerado usa SPV, owner 1x cai para trilha inferior")
		testing.expect(t, t_feq(seg_local(1, 5), 5*speed), "speed transforma timeline em posição na fonte")
	}
	segs[0].speed = 0.5
	testing.expect(t, music_owner_at(0, 5) == -1 && seg_uses_spv_at(0, 5) && seg_uses_spv_at(1, 5),
		"sem segmento 1x todas as contribuições usam SPV")
	nsegs = 1; segs[0].speed = 1; clips[0].has_audio = false
	st.playing = false
	testing.expect(t, audio_segment_active(0, 5) && music_owner_at(0, 5) == 0 && seg_uses_spv_at(0, 5),
		"src_audio pronto sem stream nativo tem fallback SPV")
	t_audio_candidate(t, 5, 0, 0)
	// Pronto é só metadado do scheduler puro: nunca liberar este falso stream.
	spv[0][0] = Spv{ok = true, key = spv_key(0, 0)}
	t_audio_candidate(t, 5, -1, 0)
	spv = {}
	clips[0].has_audio = true
	t_audio_candidate(t, 5, -1, 0)
}

@(test)
audio_overlap_scheduler_prioridades :: proc(t: ^testing.T) {
	t_audio_overlap_reset()
	defer spv = {}
	nsegs = 3
	// 0 precisa da próxima janela; 1 precisa da atual; 2 entra em 2s.
	segs[0] = Seg{src = 0, start = 0, dur = 300, track = 0, speed = 2}
	segs[1] = Seg{src = 1, start = 0, dur = 300, track = 1, speed = 0.5}
	segs[2] = Seg{src = 0, start = 102, dur = 10, track = 2, speed = 2}
	st.playing = false
	spv[0][0] = Spv{ok = true, key = spv_key(0, 0)}
	t_audio_candidate(t, 100, 1, 0) // atual de outro segmento antes do prefetch de 0
	spv[1][0] = Spv{ok = true, key = spv_key(1, 0)}
	t_audio_candidate(t, 100, 0, 1) // próxima janela antes das próximas entradas
	spv[0][1] = Spv{ok = true, key = spv_key(0, 1)}
	t_audio_candidate(t, 100, 1, 1)
	spv[1][1] = Spv{ok = true, key = spv_key(1, 1)}
	t_audio_candidate(t, 100, 2, 0)
	spv[2][0] = Spv{ok = true, key = spv_key(2, 0)}
	t_audio_candidate(t, 100, -1, 0) // current ready + next ready não repetem pedidos
	t_audio_candidate(t, 120, -1, 0) // handoff usa o segundo slot já preparado
}

@(test)
audio_overlap_scheduler_limites_e_retry :: proc(t: ^testing.T) {
	t_audio_overlap_reset()
	defer spv = {}
	nsegs = 1
	segs[0] = Seg{src = 0, start = 12, dur = 10, speed = 2}
	testing.expect(t, SPV_LOOKAHEAD == 2, "lookahead é 2s de timeline")
	t_audio_candidate(t, 9.99, -1, 0)
	t_audio_candidate(t, 10, 0, 0)
	segs[0].muted = true
	t_audio_candidate(t, 10, -1, 0)
	segs[0].muted = false; track_muted[0] = true
	t_audio_candidate(t, 10, -1, 0)
	track_muted[0] = false; track_hidden[0] = true
	t_audio_candidate(t, 10, 0, 0)
	segs[0].start = 0; segs[0].dur = 300
	k := spv_key(0, 0)
	spv[0][0] = Spv{bad_key = k, bad_n = SPV_TRIES-1}
	t_audio_candidate(t, 5, 0, 0)
	spv[0][0].bad_n = SPV_TRIES
	t_audio_candidate(t, 5, -1, 0)
	spv[0][0].bad_n += 1
	t_audio_candidate(t, 5, -1, 0)
	segs[0].in_off = 0.02
	t_audio_candidate(t, 5, 0, 0) // novo conteúdo tem orçamento novo
	spv[0][0] = Spv{ok = true, key = spv_key(0, 0)}
	t_audio_candidate(t, SPV_CHUNK-SPV_PRE, -1, 0)
	t_audio_candidate(t, SPV_CHUNK-SPV_PRE+0.01, 0, 1)
	spv[0][1] = Spv{bad_key = spv_key(0, 1), bad_n = SPV_TRIES}
	t_audio_candidate(t, 100, -1, 0)
	t_audio_candidate(t, 120, -1, 0) // retry cap também protege a janela atual
	spv[0][1].bad_n = SPV_TRIES-1
	t_audio_candidate(t, 120, 0, 1)
}

@(test)
audio_overlap_chaves_independentes :: proc(t: ^testing.T) {
	t_audio_overlap_reset()
	defer spv = {}
	nsegs = 1
	original := Seg{src = 0, start = 10, in_off = 20, dur = 300, speed = 1, vol = 1}
	segs[0] = original
	content := spv_key(0, 0); mix := audio_mix_key(0)
	testing.expect(t, spv_key(0, 1) != content, "janela faz parte da chave SPV")
	segs[0].dur += 1
	testing.expect(t, spv_key(0, 0) != content && audio_mix_key(0) != mix, "duration invalida conteúdo e mix")
	segs[0] = original; segs[0].in_off += 0.02
	testing.expect(t, spv_key(0, 0) != content && audio_mix_key(0) != mix, "offset invalida conteúdo e mix, mesmo 20ms")
	segs[0] = original; segs[0].start += 1
	testing.expect(t, spv_key(0, 0) == content && audio_mix_key(0) != mix, "start só invalida aquisição, não o WAV")
	segs[0] = original; segs[0].speed = 2
	testing.expect(t, spv_key(0, 0) != content && audio_mix_key(0) != mix, "speed invalida conteúdo e mix")
	segs[0] = original
	c := &clips[0]
	c.mix_on = false; c.mix_key = mix
	testing.expect(t, audio_mix_reacquire(c, 0), "stream parado precisa adquirir")
	c.mix_on = true
	testing.expect(t, !audio_mix_reacquire(c, 0), "mesmo trecho ativo não readquire")
	segs[0].in_off += 0.1
	testing.expect(t, audio_mix_reacquire(c, 0), "handoff 100ms precisa adquirir apesar de drift menor que 300ms")
	segs[0] = original
	segs[0].vol = 0.3; segs[0].fade_in = 2; segs[0].fade_out = 3
	testing.expect(t, spv_key(0, 0) == content && audio_mix_key(0) == mix && !audio_mix_reacquire(c, 0),
		"volume/fades são ganho ao vivo: não regeram WAV nem readquirem")
	// Compactação de segs: índice muda, mas conteúdo e origem permanecem.
	nsegs = 2; segs[1] = segs[0]
	testing.expect(t, spv_key(1, 0) == content && audio_mix_key(1) == mix && !audio_mix_reacquire(c, 1),
		"índice do segmento não é identidade")
	// Mesmo slot src reocupado por outra mídia: aid distingue a aquisição.
	clips[0].aid += 1
	testing.expect(t, audio_mix_key(0) != mix && audio_mix_reacquire(c, 0), "aid protege reuso/compactação de fonte")
	clips[0].aid -= 1
	segs[0].src = 1
	testing.expect(t, spv_key(0, 0) != content && audio_mix_key(0) != mix, "índice da fonte também invalida identidade")
}
