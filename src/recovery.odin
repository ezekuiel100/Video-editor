package main

// Cópias de recuperação NÃO são o projeto salvo. Cada processo mantém seu próprio
// lock exclusivo; uma instância nunca lê/remove a sessão de outra ainda em uso.
import rl "vendor:raylib"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import win "core:sys/windows"

AUTOSAVE_INTERVAL :: 30 * time.Second
recovery_enabled: bool
recovery_dir, recovery_path, recovery_lock_path: string
recovery_lock: win.HANDLE
recovery_last: time.Tick
recovery_text: string // última cópia publicada; evita escritas sem mudanças
recovery_candidates: [dynamic]string
recovery_index: int
recovery_candidate_lock: win.HANDLE
recovery_restored: string // origem restaurada; mantida até salvar/descartar o documento
recovery_restored_lock: win.HANDLE

recovery_automated :: proc(args: []string) -> bool {
	for a in args do if a == "-bench" || a == "-shot" || a == "-dump-export" do return true
	return false
}

recovery_open_lock :: proc(path: string, create_new := false) -> win.HANDLE {
	h := win.CreateFileW(win.utf8_to_wstring(path), win.GENERIC_READ | win.GENERIC_WRITE,
		0, nil, create_new ? win.CREATE_NEW : win.OPEN_ALWAYS, win.FILE_ATTRIBUTE_NORMAL, nil)
	return h == win.INVALID_HANDLE_VALUE ? nil : h
}

// Publica somente depois de escrever TUDO, flush e close; nunca remove o destino
// antes da substituição. Falha de disco/rename deixa a última cópia intacta.
recovery_write_atomic :: proc(path, text: string) -> bool {
	tmp := fmt.tprintf("%s.tmp", path)
	f, err := os.open(tmp, os.O_WRONLY | os.O_CREATE | os.O_TRUNC)
	if err != nil do return false
	data := transmute([]u8)text
	total := 0
	ok := true
	for total < len(data) {
		n, e := os.write(f, data[total:])
		if e != nil || n <= 0 { ok = false; break }
		total += n
	}
	if os.flush(f) != nil do ok = false
	if os.close(f) != nil do ok = false
	if ok do ok = bool(win.MoveFileExW(win.utf8_to_wstring(tmp), win.utf8_to_wstring(path),
		win.MOVEFILE_REPLACE_EXISTING | win.MOVEFILE_WRITE_THROUGH))
	if !ok do os.remove(tmp)
	return ok
}

recovery_start :: proc(dir: string) -> bool {
	recovery_dir = strings.clone(dir)
	os.make_directory(dir) // já existir é normal; criar o lock verifica a escrita
	for attempt in 0 ..< 16 {
		path := fmt.tprintf("%s/session_%d_%d_%d.ovp", dir, win.GetCurrentProcessId(), time.tick_now()._nsec, attempt)
		lp := fmt.tprintf("%s.lock", path)
		if h := recovery_open_lock(lp, true); h != nil {
			recovery_path = strings.clone(path); recovery_lock_path = strings.clone(lp)
			recovery_lock = h; recovery_enabled = true; recovery_last = time.tick_now()
			return true
		}
	}
	delete(recovery_dir); recovery_dir = ""
	return false
}

recovery_init :: proc() {
	if recovery_automated(os.args) do return
	base := os.get_env("LOCALAPPDATA", context.temp_allocator)
	if base == "" do base = os.get_env("TEMP", context.temp_allocator)
	if base == "" || !recovery_start(fmt.tprintf("%s/OdinVideoEditor-Recovery", base)) {
		set_toast("Salvamento automático indisponível — use Ctrl+S")
		return
	}
	fd: win.WIN32_FIND_DATAW
	h := win.FindFirstFileW(win.utf8_to_wstring(fmt.tprintf("%s/session_*.ovp", recovery_dir)), &fd)
	if h == win.INVALID_HANDLE_VALUE do return
	defer win.FindClose(h)
	for {
		if fd.dwFileAttributes & win.FILE_ATTRIBUTE_DIRECTORY == 0 {
			name := win.wstring_to_utf8(win.wstring(raw_data(fd.cFileName[:])), -1) or_else ""
			if name != "" do append(&recovery_candidates, fmt.aprintf("%s/%s", recovery_dir, name))
		}
		if !win.FindNextFileW(h, &fd) do break
	}
	recovery_next_candidate()
}

recovery_next_candidate :: proc() {
	for recovery_index < len(recovery_candidates) {
		p := recovery_candidates[recovery_index]
		if p != recovery_path {
			if h := recovery_open_lock(fmt.tprintf("%s.lock", p)); h != nil {
				// Arquivo pode ter sido removido entre a enumeração e a aquisição.
				if os.exists(p) {
					recovery_candidate_lock = h; modal = .Recovery; return
				}
				win.CloseHandle(h)
			}
		}
		recovery_index += 1
	}
	modal = .None
}

// Agora não / ESC: mantém o arquivo para o próximo lançamento.
recovery_postpone :: proc() {
	if recovery_candidate_lock != nil do win.CloseHandle(recovery_candidate_lock)
	recovery_candidate_lock = nil; modal = .None
}

recovery_restore :: proc() -> bool {
	if recovery_candidate_lock == nil || recovery_index >= len(recovery_candidates) do return false
	path := recovery_candidates[recovery_index]
	if !load_project(path) do return false
	// Ctrl+S deve pedir destino, nunca sobrescrever a cópia de recuperação.
	clear_proj_path(); dirty = true
	recovery_restored = strings.clone(path)
	recovery_restored_lock = recovery_candidate_lock; recovery_candidate_lock = nil
	modal = .None
	set_toast("Projeto recuperado — use Ctrl+S para salvar")
	return true
}

// Chamado SOMENTE após salvar com sucesso ou descartar conscientemente o documento
// (Novo/Abrir/fechar normal). Nunca executado por um encerramento abrupto.
recovery_document_reset :: proc() {
	if !recovery_enabled do return
	os.remove(recovery_path)
	os.remove(fmt.tprintf("%s.tmp", recovery_path))
	delete(recovery_text); recovery_text = ""
	recovery_last = time.tick_now()
	if recovery_restored != "" {
		os.remove(recovery_restored)
		win.CloseHandle(recovery_restored_lock); recovery_restored_lock = nil
		os.remove(fmt.tprintf("%s.lock", recovery_restored))
		delete(recovery_restored); recovery_restored = ""
	}
}

recovery_shutdown :: proc() {
	if !recovery_enabled do return
	recovery_document_reset()
	recovery_postpone() // candidato não restaurado permanece em disco
	win.CloseHandle(recovery_lock); recovery_lock = nil
	os.remove(recovery_lock_path)
	delete(recovery_path); recovery_path = ""
	delete(recovery_lock_path); recovery_lock_path = ""
	delete(recovery_dir); recovery_dir = ""
	for p in recovery_candidates do delete(p)
	delete(recovery_candidates); recovery_candidates = nil; recovery_index = 0
	recovery_enabled = false
}

// Separado do gate de UI para testar a persistência sem áudio/GL.
recovery_checkpoint :: proc() -> bool {
	if !recovery_enabled || !dirty do return false
	text := save_project_text()
	if text == recovery_text do return true
	if !recovery_write_atomic(recovery_path, text) do return false
	delete(recovery_text); recovery_text = strings.clone(text)
	return true
}

recovery_tick :: proc() {
	if !recovery_enabled || !dirty || should_close do return
	if time.tick_diff(recovery_last, time.tick_now()) < AUTOSAVE_INTERVAL do return
	if modal != .None || save_pending || edit_in_progress() || txt_edit || cue_focus do return
	if tl_split_drag || md_split_drag || track_resize >= 0 do return
	recovery_last = time.tick_now()
	if !recovery_checkpoint() do set_toast("Falha no salvamento automático — use Ctrl+S")
}

// Sem botão destrutivo: adiar preserva a cópia; recuperar exige Salvar como.
draw_recovery_modal :: proc(sw, sh: f32) {
	rl.DrawRectangleRec({0, 0, sw, sh}, SCRIM)
	w := min(f32(620), sw - 24); h := f32(250)
	x := (sw - w)/2; y := (sh - h)/2
	rl.DrawRectangleRounded({x, y, w, h}, 0.04, 8, SURFACE)
	rl.DrawRectangleRoundedLinesEx({x, y, w, h}, 0.04, 8, 1, LINE)
	txt("Recuperar trabalho não salvo?", x + 24, y + 20, FS_XL, TEXT)
	txt("Encontramos uma cópia de uma sessão interrompida.", x + 24, y + 65, FS_MD, TEXT)
	txt("O projeto original não será alterado.", x + 24, y + 92, FS_MD, MUTED)
	if recovery_index < len(recovery_candidates) do txt(elide(file_name(recovery_candidates[recovery_index]), FS_SM, w - 48), x + 24, y + 127, FS_SM, MUTED)
	if ui_btn({x + 24, y + h - 58, 160, 36}, "Recuperar", true) { recovery_restore(); return }
	if ui_btn({x + 194, y + h - 58, 140, 36}, "Próxima cópia", false) {
		recovery_postpone(); recovery_index += 1; recovery_next_candidate(); return
	}
	if ui_btn({x + w - 164, y + h - 58, 140, 36}, "Agora não", false) do recovery_postpone()
}
