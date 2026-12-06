package main

// Compartilha os globais com segs_test.odin: rodar SOMENTE com
// -define:ODIN_TEST_THREADS=1. Nenhum teste abre mídia, áudio ou janela/GL.
// Todos os arquivos pertencem a uma pasta exclusiva dentro do workspace;
// a limpeza usa os.remove nos caminhos registrados, nunca remoção recursiva.
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import win "core:sys/windows"
import rl "vendor:raylib"

Recovery_Test_Files :: struct {
	dir: string,
	paths: [dynamic]string,
}

t_recovery_files :: proc(t: ^testing.T) -> Recovery_Test_Files {
	cwd, err := os.get_working_directory(context.temp_allocator)
	if !testing.expect(t, err == nil, "workspace disponível") do return {}
	dir := fmt.aprintf("%s/_recovery_test_%d_%d", cwd, win.GetCurrentProcessId(), time.tick_now()._nsec)
	if !testing.expect(t, !os.exists(dir), "pasta exclusiva não pode preexistir") {
		delete(dir); return {}
	}
	if !testing.expect(t, os.make_directory(dir) == nil, "cria pasta exclusiva") {
		delete(dir); return {}
	}
	t_reset()
	nclips = 0
	dirty = false; modal = .None
	clear_proj_path()
	return Recovery_Test_Files{dir = dir}
}

t_recovery_own :: proc(f: ^Recovery_Test_Files, name: string) -> string {
	p := fmt.aprintf("%s/%s", f.dir, name)
	append(&f.paths, p)
	return p
}

t_recovery_session :: proc(t: ^testing.T, f: ^Recovery_Test_Files) -> bool {
	if !testing.expect(t, recovery_start(f.dir), "inicia sessão isolada") do return false
	append(&f.paths, strings.clone(recovery_path), strings.clone(recovery_lock_path), fmt.aprintf("%s.tmp", recovery_path))
	return true
}

// Não usa clip_close: mesmo um clipe sintético tentaria remover _full.ogg.
// Estes testes só alocam texto/cues/nomes, sem recursos de mídia reais.
t_recovery_free_clips :: proc() {
	for i in 0 ..< nclips {
		c := &clips[i]
		caps_free(c)
		delete(c.text); delete(c.name); delete(c.aud_path)
		c^ = {}
	}
	nclips = 0; nsegs = 0
}

t_recovery_cleanup :: proc(t: ^testing.T, f: ^Recovery_Test_Files) {
	recovery_shutdown()
	t_recovery_free_clips()
	clear_proj_path()
	if toast_msg != nil { delete(toast_msg); toast_msg = nil }
	t_reset(); nclips = 0; dirty = false; modal = .None
	undo_top = 0; redo_top = 0; committed_ok = false
	for p in f.paths {
		os.remove(p)
		testing.expect(t, !os.exists(p), "remove somente arquivo próprio após fechar handles")
		delete(p)
	}
	delete(f.paths)
	testing.expect(t, os.remove(f.dir) == nil, "pasta própria fica vazia, sem tmp/locks esquecidos")
	delete(f.dir)
}

t_recovery_contents :: proc(t: ^testing.T, path, expected: string) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, err == nil && string(data) == expected, "conteúdo completo do snapshot")
}

@(test)
recovery_automated_args :: proc(t: ^testing.T) {
	testing.expect(t, !recovery_automated(nil), "sem argumentos é interativo")
	testing.expect(t, !recovery_automated([]string{"editor.exe", "projeto.ovp"}), "abrir projeto é interativo")
	for flag in ([]string{"-bench", "-shot", "-dump-export"}) {
		testing.expect(t, recovery_automated([]string{flag}), "flag isolada desativa recovery")
		testing.expect(t, recovery_automated([]string{"editor.exe", "outro", flag, "fim"}), "flag em qualquer posição")
	}
	testing.expect(t, !recovery_automated([]string{"--bench", "-BENCH", "-shot-extra", "arquivo-dump-export.ovp"}), "somente flags exatas")
}

@(test)
recovery_atomic_replace_and_failed_rename :: proc(t: ^testing.T) {
	f := t_recovery_files(t); if f.dir == "" do return
	defer t_recovery_cleanup(t, &f)
	path := t_recovery_own(&f, "atomic.ovp")
	tmp := t_recovery_own(&f, "atomic.ovp.tmp")
	first := "snapshot anterior bem maior\nacentuação: ç ã\nfim\n"
	testing.expect(t, recovery_write_atomic(path, first), "primeira publicação")
	t_recovery_contents(t, path, first)
	second := "novo\nç\n"
	testing.expect(t, recovery_write_atomic(path, second), "substitui arquivo completo, inclusive encurtando")
	t_recovery_contents(t, path, second)
	testing.expect(t, !os.exists(tmp), "rename consome temporário")
	h := recovery_open_lock(path)
	if !testing.expect(t, h != nil, "Win32 abre destino com share=0") do return
	ok := recovery_write_atomic(path, "não deve substituir o último snapshot\n")
	win.CloseHandle(h) // leitura/limpeza só depois de liberar o destino exclusivo
	testing.expect(t, !ok, "MoveFileEx falha quando destino está aberto sem compartilhamento")
	t_recovery_contents(t, path, second)
	testing.expect(t, !os.exists(tmp), "falha de rename limpa tmp e preserva snapshot")
	testing.expect(t, recovery_write_atomic(path, "depois do unlock"), "publicação funciona após fechar handle")
	t_recovery_contents(t, path, "depois do unlock")
}

@(test)
recovery_session_unique_owned_locks :: proc(t: ^testing.T) {
	f := t_recovery_files(t); if f.dir == "" do return
	defer t_recovery_cleanup(t, &f)
	if !t_recovery_session(t, &f) do return
	first_dir, first_path, first_lp, first_h := recovery_dir, recovery_path, recovery_lock_path, recovery_lock
	// Mantém a primeira sessão viva enquanto os globais passam a representar outra.
	defer delete(first_dir)
	defer delete(first_path)
	defer delete(first_lp)
	defer win.CloseHandle(first_h)
	h := recovery_open_lock(first_lp)
	testing.expect(t, h == nil, "lock pertencente à primeira sessão não pode ser adquirido")
	if h != nil do win.CloseHandle(h)
	recovery_dir = ""; recovery_path = ""; recovery_lock_path = ""; recovery_lock = nil; recovery_enabled = false
	if !t_recovery_session(t, &f) do return
	testing.expect(t, recovery_enabled && recovery_lock != nil, "segunda sessão também possui lock")
	testing.expect(t, recovery_path != first_path && recovery_lock_path != first_lp, "sessões simultâneas têm nomes diferentes")
	for lp in ([]string{first_lp, recovery_lock_path}) {
		owned := recovery_open_lock(lp)
		testing.expect(t, owned == nil, "nenhuma sessão pode tomar lock da outra")
		if owned != nil do win.CloseHandle(owned)
	}
}

@(test)
recovery_checkpoint_preserves_document_and_skips_unchanged :: proc(t: ^testing.T) {
	f := t_recovery_files(t); if f.dir == "" do return
	defer t_recovery_cleanup(t, &f)
	if !t_recovery_session(t, &f) do return
	ci := new_text_clip("Título ainda não salvo", 0.08, rl.WHITE)
	if !testing.expect(t, ci >= 0, "cria título sem mídia") do return
	add_seg(ci, 0, 0, 3)
	original := t_recovery_own(&f, "original.ovp")
	set_proj_path(original)
	testing.expect(t, !recovery_checkpoint() && !os.exists(recovery_path), "documento limpo não cria snapshot")
	dirty = true
	expected := strings.clone(save_project_text()); defer delete(expected)
	testing.expect(t, recovery_checkpoint(), "documento sujo cria snapshot")
	t_recovery_contents(t, recovery_path, expected)
	testing.expect(t, dirty && proj_path == original && !os.exists(original), "checkpoint não salva nem muda destino do documento")
	testing.expect(t, recovery_text == expected, "cache contém publicação completa")
	h := recovery_open_lock(recovery_path)
	if !testing.expect(t, h != nil, "bloqueia destino para provar ausência de reescrita") do return
	unchanged := recovery_checkpoint()
	segs[0].px = 0.25
	changed := recovery_checkpoint()
	win.CloseHandle(h)
	testing.expect(t, unchanged, "conteúdo idêntico retorna sucesso mesmo com rename impossível")
	testing.expect(t, !changed, "conteúdo alterado realmente tenta publicar e falha sob lock")
	testing.expect(t, recovery_text == expected && dirty && proj_path == original, "falha não avança cache nem limpa dirty/destino")
	t_recovery_contents(t, recovery_path, expected)
	testing.expect(t, recovery_checkpoint(), "mudança é publicada após liberar destino")
	t_recovery_contents(t, recovery_path, save_project_text())
}

// O load_project chama clip_close no projeto anterior. Dá a qualquer clipe
// sintético um aud_path próprio para que até seu _full.ogg seja estritamente local.
t_recovery_safe_close_paths :: proc(f: ^Recovery_Test_Files) {
	for i in 0 ..< nclips {
		p := t_recovery_own(f, fmt.tprintf("synthetic_%d.wav", i))
		delete(clips[i].aud_path); clips[i].aud_path = strings.clone(p)
		t_recovery_own(f, fmt.tprintf("synthetic_%d.wav_full.ogg", i))
	}
}

t_recovery_seed :: proc(t: ^testing.T) {
	ti := new_text_clip("Título recuperável", 0.075, rl.Color{20, 40, 80, 255})
	cues := []CapCue{{0.2, 1.4, "Primeira fala"}, {2.0, 3.6, "Segunda fala com ç"}}
	ci := new_caps_clip(cues, 0.055, rl.Color{210, 220, 230, 255}, 4)
	if !testing.expect(t, ti >= 0 && ci >= 0, "cria somente fontes sintéticas") do return
	clips[ci].cap_preset = .Marker
	clips[ci].cap_stroke = 0.3; clips[ci].cap_box = 0.6
	clips[ci].cap_box_col = {10, 20, 30, 255}; clips[ci].cap_upper = true
	add_seg(ti, 0, 0, 4, 0)
	add_seg(ci, 1, 0, 4, 1)
	segs[0].fx_bright = 0.15; segs[0].fx_satur = 0.8
	nfx = 1
	fxsegs[0] = FxSeg{kind = FX_BLUR_PART, track = 2, start = 0.5, dur = 2.5,
		amount = 0.4, radius = 0.6, cx = 0.2, cy = -0.1, wobble = 0.3, speed = 1.2, angle = 0.7}
}

t_recovery_roundtrip :: proc(t: ^testing.T) {
	if !testing.expect(t, nclips == 2 && nsegs == 2 && nfx == 1, "restaura títulos, legendas, segmentos e efeito") do return
	testing.expect(t, clips[0].is_text && clips[0].text == "Título recuperável" && t_feq(clips[0].text_size, 0.075), "título e tamanho")
	testing.expect(t, clips[0].text_color == rl.Color{20, 40, 80, 255}, "cor do título")
	c := &clips[1]
	testing.expect(t, c.is_text && c.is_caps && t_feq(c.dur, 4) && t_feq(c.text_size, 0.055), "fonte de legendas e duração")
	testing.expect(t, c.cap_preset == .Marker && t_feq(c.cap_stroke, 0.3) && t_feq(c.cap_box, 0.6) && c.cap_upper, "estilo das legendas")
	testing.expect(t, c.cap_box_col == rl.Color{10, 20, 30, 255}, "cor da caixa")
	if testing.expect(t, len(c.caps) == 2, "duas falas restauradas") {
		testing.expect(t, c.caps[0].text == "Primeira fala" && t_feq(c.caps[0].t0, 0.2) && t_feq(c.caps[0].t1, 1.4), "primeiro cue")
		testing.expect(t, c.caps[1].text == "Segunda fala com ç" && t_feq(c.caps[1].t0, 2) && t_feq(c.caps[1].t1, 3.6), "segundo cue")
	}
	testing.expect(t, segs[0].src == 0 && segs[1].src == 1 && segs[1].track == 1 && t_feq(segs[1].start, 1), "referências e posição dos segmentos")
	testing.expect(t, t_feq(segs[0].fx_bright, 0.15) && t_feq(segs[0].fx_satur, 0.8), "efeitos do segmento")
	e := fxsegs[0]
	testing.expect(t, e.kind == FX_BLUR_PART && e.track == 2 && t_feq(e.start, 0.5) && t_feq(e.dur, 2.5), "efeito de faixa e localização")
	testing.expect(t, t_feq(e.amount, 0.4) && t_feq(e.radius, 0.6) && t_feq(e.cx, 0.2) && t_feq(e.cy, -0.1) && t_feq(e.wobble, 0.3) && t_feq(e.speed, 1.2) && t_feq(e.angle, 0.7), "todos os parâmetros do efeito")
}

@(test)
recovery_restore_stale_synthetic_until_save_or_reset :: proc(t: ^testing.T) {
	f := t_recovery_files(t); if f.dir == "" do return
	defer t_recovery_cleanup(t, &f)
	// Exercita os dois pontos de descarte da origem: salvar e reset explícito.
	for save_after in ([]bool{true, false}) {
		if !t_recovery_session(t, &f) do return
		stale := t_recovery_own(&f, save_after ? "session_stale_save.ovp" : "session_stale_reset.ovp")
		lp := t_recovery_own(&f, save_after ? "session_stale_save.ovp.lock" : "session_stale_reset.ovp.lock")
		t_recovery_seed(t)
		testing.expect(t, recovery_write_atomic(stale, save_project_text()), "snapshot de outra sessão interrompida")
		t_recovery_own(&f, save_after ? "session_stale_save.ovp.tmp" : "session_stale_reset.ovp.tmp")
		t_recovery_safe_close_paths(&f)
		if !testing.expect(t, load_project(stale), "load_project aceita roundtrip sem importar mídia real") do return
		t_recovery_roundtrip(t)
		t_recovery_free_clips(); nfx = 0
		clear_proj_path()
		new_text_clip("Documento substituído", 0.1, rl.WHITE)
		t_recovery_safe_close_paths(&f)
		dirty = true
		append(&recovery_candidates, strings.clone(stale))
		recovery_next_candidate()
		if !testing.expect(t, modal == .Recovery && recovery_candidate_lock != nil, "seleciona candidato separado e adquire lock") do return
		owned := recovery_candidate_lock
		if !testing.expect(t, recovery_restore(), "restaura projeto válido") do return
		t_recovery_roundtrip(t)
		testing.expect(t, dirty && proj_path == "" && modal == .None, "restaurado fica sujo e exige Salvar como")
		testing.expect(t, recovery_restored == stale && recovery_restored_lock == owned && recovery_candidate_lock == nil, "transfere posse do lock")
		testing.expect(t, os.exists(stale) && os.exists(lp), "restaurar não apaga origem")
		other := recovery_open_lock(lp)
		testing.expect(t, other == nil, "origem restaurada continua protegida")
		if other != nil do win.CloseHandle(other)
		testing.expect(t, recovery_checkpoint() && os.exists(stale), "checkpoint da sessão atual não descarta origem recuperada")
		if save_after {
			saved := t_recovery_own(&f, "saved.ovp")
			testing.expect(t, save_project(saved), "Salvar como conclui documento")
			testing.expect(t, !dirty && proj_path == saved && os.exists(saved), "salvar estabelece destino normal")
			t_recovery_roundtrip(t)
		} else {
			recovery_document_reset()
		}
		testing.expect(t, !os.exists(stale) && !os.exists(lp) && !os.exists(recovery_path), "save/reset descarta somente snapshots consumidos")
		testing.expect(t, recovery_restored == "" && recovery_restored_lock == nil && recovery_text == "", "reset libera posse e cache")
		h := recovery_open_lock(lp, true)
		testing.expect(t, h != nil, "lock restaurado foi fechado, pode ser recriado")
		if h != nil do win.CloseHandle(h)
		os.remove(lp)
		recovery_shutdown()
		t_recovery_free_clips(); nfx = 0
		clear_proj_path()
	}
}

@(test)
recovery_malformed_preserves_current_and_candidate_lock :: proc(t: ^testing.T) {
	f := t_recovery_files(t); if f.dir == "" do return
	defer t_recovery_cleanup(t, &f)
	if !t_recovery_session(t, &f) do return
	path := t_recovery_own(&f, "session_malformed.ovp")
	lp := t_recovery_own(&f, "session_malformed.ovp.lock")
	t_recovery_own(&f, "session_malformed.ovp.tmp")
	testing.expect(t, recovery_write_atomic(path, "OVP1\nmedia 0\nseg 1\ninvalid\n"), "arquivo truncado com cabeçalho válido")
	t_recovery_seed(t)
	current := t_recovery_own(&f, "current.ovp")
	set_proj_path(current); dirty = true
	testing.expect(t, recovery_checkpoint(), "snapshot atual antes da tentativa")
	before := strings.clone(save_project_text()); defer delete(before)
	append(&recovery_candidates, strings.clone(path))
	recovery_next_candidate()
	if !testing.expect(t, recovery_candidate_lock != nil && modal == .Recovery, "candidato inválido possui lock") do return
	h := recovery_candidate_lock
	testing.expect(t, !recovery_restore(), "restore rejeita conteúdo malformado antes de limpar projeto")
	testing.expect(t, save_project_text() == before && dirty && proj_path == current, "projeto atual integralmente preservado")
	testing.expect(t, recovery_candidate_lock == h && recovery_index == 0 && modal == .Recovery, "falha mantém candidato, modal e lock")
	testing.expect(t, recovery_restored == "" && recovery_restored_lock == nil && os.exists(path), "origem inválida não é consumida")
	t_recovery_contents(t, recovery_path, before)
	other := recovery_open_lock(lp)
	testing.expect(t, other == nil, "falha não abandona lock do candidato")
	if other != nil do win.CloseHandle(other)
	recovery_postpone()
	testing.expect(t, recovery_candidate_lock == nil && modal == .None && os.exists(path), "adiar libera lock, preservando origem")
	h = recovery_open_lock(lp)
	testing.expect(t, h != nil, "lock pode ser adquirido depois de adiar")
	if h != nil do win.CloseHandle(h)
}


@(test)
recovery_close_during_modal_preserves_unsaved :: proc(t: ^testing.T) {
	t_reset(); nclips = 0
	defer { dirty = false; modal = .None; pending_action = .None; should_close = false }
	for active in ([]Modal{.Export, .Caps, .Silence, .ProjSettings}) {
		dirty = true; modal = active; pending_action = .None; should_close = false
		request_close()
		testing.expect(t, modal == .Confirm && pending_action == .Close && !should_close,
			"Alt+F4 com modal aberto não pode limpar a recuperação de trabalho não salvo")
	}
	modal = .Recovery; dirty = false; should_close = false
	request_close()
	testing.expect(t, should_close && modal == .None, "fechar prompt de startup adia recuperação sem travar")
}
