package main

import rl "vendor:raylib"
import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import win "core:sys/windows"

// --- exportação (render via ffmpeg -filter_complex, thread de fundo) ---
export_run:   bool // atômico: exportando
export_pct:   f32  // progresso 0..1 (escrito pela thread, lido no draw)
export_ok:    bool // resultado (válido quando export_run cai p/ false)
export_total: f32  // duração total (p/ calcular o %)
export_out:   string // caminho do arquivo de saída (heap)
export_thr:   ^thread.Thread
export_job:   win.HANDLE // mata o ffmpeg do export ao fechar o app
export_r:     ^os.File   // ponta de leitura do -progress (stderr do ffmpeg)
export_ps:    os.Process
// o HANDLE de export_ps deixa de ser válido no process_wait (o core:os o fecha lá), mas
// export_run só cai depois — pausar/cancelar nessa fresta operavam sobre um handle morto,
// que o Windows pode ter reciclado para outro processo. O mutex fecha a janela: o worker
// derruba `export_ps_ok` ANTES de esperar, e cancel/pause só tocam no handle segurando-o.
export_ps_mu: sync.Mutex
export_ps_ok: bool
// última linha de ERRO do ffmpeg (stderr). O `-progress pipe:2` mistura progresso e erro no
// mesmo fluxo e o worker descartava tudo que não era progresso: sem console, a causa real de
// uma falha se perdia por completo e o usuário só via "Falha na exportação".
export_err:   [240]u8
export_err_n: int
export_was_running: bool  // (main) p/ avisar quando terminar
export_gpu:   bool = false // codificar com NVENC (GPU); default false até probe_nvenc no startup
export_nvenc_ok: bool // GPU NVIDIA com h264_nvenc utilizável (medido 1× no startup)
export_used_gpu: bool // esta corrida pediu NVENC — se falhar, tenta de novo por CPU uma vez
export_gpu_fallback: bool // true = a corrida atual JÁ é o retry por CPU (não re-tenta)
// pedido de export adiado: o botão do modal vive no draw (GL), mas o start real roda no
// update — evita spawn/pipe/thread no meio do BeginDrawing e deixa o render_text_png
// (também GL) fora da passagem de desenho da UI.
export_pending: bool
export_pending_path: string // heap, dono; caminho de saída enfileirado
export_pending_gpu: bool
// Exportação em lote: cada item recorta o composto final no intervalo de um clipe-base.
export_individual: bool
export_range_on: bool
export_range_start, export_range_end: f32
ExportItem :: struct {
	path: string,
	start, end: f32,
}
export_queue: [dynamic]ExportItem
export_queue_pos: int
export_queue_gpu: bool
export_queue_active: bool
// QUALIDADE da exportação: define o CQ (NVENC) / CRF (x264) — nº maior = arquivo menor.
// Auto = qualidade alta com TETO de bitrate ≈ o da fonte (mantém o arquivo ~ tamanho do
// original em vez de inchar). Padrão: Média (equilíbrio tamanho×qualidade).
ExportQual :: enum { High, Medium, Low, Auto }
export_qual: ExportQual = .Medium
// FORMATO/codec de saída (barra lateral do modal de exportar):
//   MP4 = H.264 (máx. compatibilidade), HEVC = H.265 (menor, menos compatível),
//   WEBM = VP9 (web; sempre CPU, mais lento), MP3 = só a trilha de áudio.
ExportFmt :: enum { MP4, HEVC, WEBM, MP3 }
export_fmt: ExportFmt = .MP4
export_fmt_ext :: proc(f: ExportFmt) -> string {
	switch f {
	case .WEBM: return ".webm"
	case .MP3:  return ".mp3"
	case .MP4, .HEVC: return ".mp4"
	}
	return ".mp4"
}

// editor.exe -dump-export projeto.ovp [saida.mp4]
// monta o MESMO comando do botão Exportar (dry, sem GL) e roda o ffmpeg com loglevel info
// p/ ver a causa real — o toast da UI só guarda a última linha (quase sempre o -22 genérico).
dump_export_cli :: proc() -> bool {
	if len(os.args) < 3 || os.args[1] != "-dump-export" do return false
	ovp := os.args[2]
	out := len(os.args) >= 4 ? os.args[3] : "dump_out.mp4"
	data, rerr := os.read_entire_file(ovp, context.temp_allocator)
	if rerr != nil {
		fmt.eprintfln("nao abriu %s: %v", ovp, rerr)
		return true
	}
	lines := strings.split_lines(string(data), context.temp_allocator)
	if len(lines) < 1 || strings.trim_space(lines[0]) != "OVP1" {
		fmt.eprintfln("ovp invalido")
		return true
	}
	ar_auto = false
	mpaths := make([dynamic]string, context.temp_allocator)
	Seg2 :: struct { fields: [OVP_SEG_N]f32, cutout: Cutout }
	segd := make([dynamic]Seg2, context.temp_allocator)
	res_w, res_h := 1920, 1080
	lnv := 3
	li := 1
	for li < len(lines) {
		ln := strings.trim_space(lines[li]); li += 1
		if ln == "" do continue
		toks := strings.fields(ln, context.temp_allocator)
		if len(toks) == 0 do continue
		switch toks[0] {
		case "canvas_blur":
			canvas_blur, canvas_blur_amount = canvas_blur_parse(toks)
		case "res":
			if len(toks) >= 3 {
				res_w = strconv.parse_int(toks[1]) or_else res_w
				res_h = strconv.parse_int(toks[2]) or_else res_h
			}
		case "tracks":
			if len(toks) >= 2 do lnv = strconv.parse_int(toks[1]) or_else lnv
		case "media":
			n := len(toks) >= 2 ? (strconv.parse_int(toks[1]) or_else 0) : 0
			for _ in 0 ..< n {
				if li < len(lines) {
					append(&mpaths, strings.trim_space(lines[li]))
					li += 1
				}
			}
        case "cutout":
            mi:=len(toks)>1 ? (strconv.parse_int(toks[1]) or_else -1) : -1
            if mi<0 || mi>=len(segd) || li>=len(lines) { fmt.eprintln("invalid cutout"); return true }
            co,valid:=cutout_parse(toks,strings.trim_space(lines[li])); li+=1
            if !valid { fmt.eprintln("invalid cutout metadata"); return true }
            segd[mi].cutout=co
		case "seg":
			n := len(toks) >= 2 ? (strconv.parse_int(toks[1]) or_else 0) : 0
			for _ in 0 ..< n {
				if li >= len(lines) do break
				ft := strings.fields(strings.trim_space(lines[li]), context.temp_allocator); li += 1
				s: Seg2
				s.fields[14] = 1
				for k in 0 ..< min(OVP_SEG_N, len(ft)) do s.fields[k] = f32(strconv.parse_f64(ft[k]) or_else 0)
				append(&segd, s)
			}
		}
	}
	nclips = 0
	nsegs = 0
	nfx = 0
	g_nv = clamp(lnv, 1, MAXV)
	set_proj_res(res_w, res_h)
	for p in mpaths {
		if strings.has_prefix(p, "#") do continue
		i := nclips
		if i >= MAX_CLIPS do break
		clips[i] = Clip{}
		clips[i].path = p
		dur, v_dur, _, vw, vh, _ := video_probe(p)
		clips[i].dur = dur
		clips[i].v_dur = v_dur > 0 ? v_dur : dur
		clips[i].vw = vw
		clips[i].vh = vh
		clips[i].src_audio = probe_has_audio(p)
		intrinsics.atomic_store(&clips[i].probed, true)
		nclips += 1
		fmt.printfln("media %d: %s dur=%.3f v_dur=%.3f %dx%d audio=%v", i, p, dur, clips[i].v_dur, vw, vh, clips[i].src_audio)
	}
	for s in segd {
		f := s.fields
		si := add_seg(int(f[0]), f[2], f[3], f[4], int(f[1]))
		if si >= 0 { seg_apply_ovp_fields(&segs[si], f); segs[si].cutout=s.cutout }
	}
	fmt.printfln("proj %dx%d nclips=%d nsegs=%d total=%.3f", proj_w, proj_h, nclips, nsegs, timeline_dur())
	args, graph, ok := export_build_args(out, false, true)
	if !ok {
		fmt.eprintfln("export_build_args recusou")
		return true
	}
	fmt.println("--- GRAPH ---")
	fmt.println(graph)
	fmt.println("--- ARGS ---")
	for a in args do fmt.println(a)
	fg_path := fmt.tprintf("%s_dump_fgraph.txt", AUDIO_BASE)
	if os.write_entire_file(fg_path, transmute([]u8)graph) != nil {
		fmt.eprintfln("falha ao gravar %s", fg_path)
		return true
	}
	run := make([dynamic]string, context.temp_allocator)
	for a in args {
		if a == "-filter_complex_script" {
			append(&run, a)
			continue
		}
		if strings.contains(a, "_fgraph.txt") {
			append(&run, fg_path)
			continue
		}
		if a == "pipe:1" {
			append(&run, fmt.tprintf("%s_dump_prev.raw", AUDIO_BASE))
			continue
		}
		if a == "-loglevel" {
			append(&run, a, "warning")
			continue
		}
		if a == "error" && len(run) > 0 && run[len(run)-1] == "warning" do continue
		append(&run, a)
	}
	fmt.printfln("--- RUN ffmpeg loglevel warning ---")
	// o pipe:1 virou arquivo acima, então o que chega aqui é o stderr do ffmpeg
	log, state, e := exec_capture(run[:], merge = true)
	fmt.printfln("exec_err=%v exited=%v code=%d", e, state.exited, state.exit_code)
	fmt.println("--- STDERR ---")
	fmt.println(string(log))
	return true
}
// prévia AO VIVO da exportação: um 2º ramo do filtro (split) manda frames rgb24
// reduzidos pelo stdout; a thread os lê e a main sobe na textura do overlay.
PREV_W :: i32(480)
PREV_H :: i32(270)
PREV_BYTES :: int(PREV_W) * int(PREV_H) * 3
export_prev_r:    ^os.File        // stdout do ffmpeg: frames rgb24 da prévia
export_prev_thr:  ^thread.Thread
export_prev_a:    []u8            // buffer duplo (evita rasgo entre worker e main)
export_prev_b:    []u8
export_prev_pub:  int = -1        // atômico: slot publicado (0=a, 1=b, -1=nenhum)
export_prev_wslot: int            // (worker) slot que está preenchendo
export_prev_seq:  int             // atômico: nº de frames publicados
export_prev_last: int             // (main) último seq já subido na textura
export_prev_tex:  rl.Texture2D
export_prev_tex_ok: bool
export_paused: bool // (main) ffmpeg suspenso
export_cancel: bool // (main) exportação cancelada pelo usuário (não é falha)
export_tmp_files: [dynamic]string // PNGs de texto gerados p/ o export (removidos no fim)
// preenchidos só durante export_build_args: segmento vira still (último frame congelado)
// quando o corte cai depois do fim do stream de vídeo (áudio da live continua).
exp_still: [MAX_SEGS]bool
exp_ainp:  [MAX_SEGS]int // input de áudio; -1 = usar o mesmo de seg_inp (vídeo)

// FONTES POR movie= (não por -i): trechos de vídeo/áudio de arquivo entram no grafo pelo
// filtro `movie`, que decodifica SOB DEMANDA (o grafo puxa o frame quando o concat/amix
// pede). Com um `-ss X -copyts -i` por segmento o agendador do ffmpeg lê todos os inputs
// em paralelo e, a partir de ~4 trechos da mesma live, o concat trava na troca de
// segmento (0% CPU, arquivo parado — reproduzido fora do editor com o grafo salvo).
// Índices >= MOVIE_BASE em seg_inp/exp_ainp apontam p/ exp_movies[n - MOVIE_BASE].
// O movie mantém os timestamps ABSOLUTOS da fonte (como o -copyts), então os trim/atrim
// do grafo não mudam. PNG/texto/mapas continuam como -i (1 frame, sem seek).
// O que o -i fazia de graça e o movie NÃO faz (ver exp_movie_head): auto-rotação de
// celular e reconfigurar o grafo quando a live muda de resolução no meio do arquivo.
MOVIE_BASE :: 1 << 16
ExpMovie :: struct {
	path: string,
	seek: f32,
	w, h: i32, // dimensões de EXIBIÇÃO do probe (já com a rotação); 0 = não normaliza
	rot:  int, // rotação de exibição em graus horários (0/90/180/270)
	fps:  int, // taxa CFR antes do trim (0 = 30fps; >30 quando slow-motion)
	v, a: bool,
	aend: f32,    // fim (tempo da fonte) do último atrim que lê o áudio deste movie
	arep: string, // pedaço de áudio REPARADO que cobre [seek, aend]; "" = áudio da própria fonte
}
exp_movies: [dynamic]ExpMovie

// ÁUDIO CORROMPIDO NA FONTE. Live gravada costuma ter frames AAC com lixo (perda de pacote,
// reconexão). Pelo -i o ffmpeg só avisa e pula o frame; pelo movie= (ver MOVIE_BASE) o
// primeiro frame inválido derruba o grafo inteiro ("Error sending frames to consumers:
// Invalid data found") e o toast mostrava só a queixa do decoder ("Number of bands (63)
// exceeds limit (42)"). O movie não tem opção p/ ignorar erro de decode.
// Saída: quando o export morre assim, as fontes de áudio dele entram em export_arep_bad e o
// trecho de áudio que cada movie lê é regravado ANTES do render por um ffmpeg com -i (que
// pula os frames ruins) num FLAC em .mka. -copyts mantém o PTS absoluto da fonte, então os
// atrim do grafo não mudam; aresample=async=1 tapa com silêncio o buraco do frame pulado.
// Só o trecho exportado (+ folga) é regravado, não a live inteira.
ARep :: struct {
	path, file: string, // fonte e pedaço reparado (%TEMP%, some no close_now/sweep)
	t0, t1:     f32,    // intervalo coberto, em tempo da fonte (o mesmo do -ss)
}
export_arep_bad:   [dynamic]string // fontes cujo áudio já derrubou um export nesta sessão
export_arep_done:  [dynamic]ARep   // pedaços prontos (reusados por exports seguintes / lote)
export_arep_todo:  [dynamic]ARep   // fila da fase de reparo em curso
export_arep_pos:   int
export_arep_run:   bool   // o ffmpeg em voo é um reparo, não o render
export_arep_tried: bool   // esta corrida já reparou: nova falha vira toast (sem laço)
export_arep_out:   string // saída e GPU do render que continua depois do reparo
export_arep_gpu:   bool
export_arep_seq:   int
export_bad_data:   bool   // o stderr teve "Invalid data found" (decode quebrado)
export_last_apaths: [dynamic]string // fontes de áudio (movie) do último render disparado
exp_arep_need:     [dynamic]ARep   // (temp) o que o build pediu e ainda não existe

exp_add_movie :: proc(c: ^Clip, seek: f32, fps := 30) -> int {
	m := ExpMovie{ path = c.path, seek = seek, w = c.vw, h = c.vh, fps = fps }
	if !c.is_audio && !c.is_img {
		probed := false
		for o in exp_movies do if o.path == c.path { m.rot = o.rot; probed = true; break }
		if !probed && os.exists(c.path) do m.rot = exp_probe_rot(c.path) // testes: path falso, sem rotação
	}
	append(&exp_movies, m)
	return MOVIE_BASE + len(exp_movies) - 1
}

// rotação que o ffmpeg aplicaria no -i (autorotate). ffprobe dá a side data `rotation`
// em graus ANTI-horários (-90 = celular deitado) e a tag antiga `rotate` em horários.
exp_probe_rot :: proc(path: string) -> int {
	out, _, e := exec_capture([]string{
		"ffprobe", "-v", "error", "-select_streams", "v:0",
		"-show_entries", "stream_side_data=rotation:stream_tags=rotate", "-of", "default=nw=1", path,
	})
	if e != nil do return 0
	theta := 0
	for ln in strings.split_lines(string(out), context.temp_allocator) {
		l := strings.trim_space(ln)
		eq := strings.index_byte(l, '=')
		if eq <= 0 do continue
		v, ok := strconv.parse_f64(strings.trim_space(l[eq+1:]))
		if !ok do continue
		key := l[:eq]
		if key == "rotation" do theta = -int(math.round(v))
		else if strings.has_suffix(key, "rotate") do theta = int(math.round(v))
	}
	return ((theta % 360) + 360 + 45) % 360 / 90 * 90
}

// rótulo do stream de vídeo/áudio da entrada `n` ("[3:v]" ou "[mv0]") e marca o uso:
// o movie só declara as saídas usadas (saída sem consumidor derruba o grafo).
exp_vin :: proc(n: int) -> string {
	if n >= MOVIE_BASE { exp_movies[n - MOVIE_BASE].v = true; return fmt.tprintf("[mv%d]", n - MOVIE_BASE) }
	return fmt.tprintf("[%d:v]", n)
}
exp_ain :: proc(n: int) -> string {
	if n >= MOVIE_BASE { exp_movies[n - MOVIE_BASE].a = true; return fmt.tprintf("[ma%d]", n - MOVIE_BASE) }
	return fmt.tprintf("[%d:a]", n)
}

// caminho como valor de opção do movie dentro do grafo: 2 níveis de escape. Nível da
// opção: \ ' : levam barra; nível do grafo: tudo entre aspas simples (' vira '\'').
// Barras invertidas do Windows viram / (o ffmpeg aceita e some um nível de escape).
exp_movie_path :: proc(p: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '\'')
	for r in p {
		c := r == '\\' ? '/' : r
		switch c {
		case ':':  strings.write_string(&b, "\\:")
		case '\'': strings.write_string(&b, "\\'\\''") // \' (opção) com a aspa fechando/reabrindo o grafo
		case:      strings.write_rune(&b, c)
		}
	}
	strings.write_byte(&b, '\'')
	return strings.to_string(b)
}

// cabeça do grafo: um `movie=` por fonte usada, com as saídas [mvK]/[maK].
// O vídeo sai NORMALIZADO p/ o que o resto do grafo supõe (w×h do probe, já girado):
//   - rotação: o -i auto-rotaciona o celular; o movie não. transpose/flip aqui.
//   - resolução: live muda de tamanho no meio do arquivo (medido: 640x1280 → 320x640 →
//     720x1280 na mesma live). O -i reconstruía o grafo inteiro a cada troca; o movie não,
//     e os filtros seguintes ficavam com o tamanho velho (imagem deslocada + faixa verde).
//     scale+pad com eval=frame reajusta a cada quadro e mantém a saída sempre w×h.
exp_movie_head :: proc() -> string {
	b := strings.builder_make(context.temp_allocator)
	for m, k in exp_movies {
		if !m.v && !m.a do continue
		a := m.a
		if a && m.arep != "" {
			// áudio do pedaço reparado (sem seek: ele já começa no trecho); o vídeo segue da fonte
			fmt.sbprintf(&b, "movie=%s:s=da[ma%d];", exp_movie_path(m.arep), k)
			a = false
			if !m.v do continue
		}
		strings.write_string(&b, "movie=")
		strings.write_string(&b, exp_movie_path(m.path))
		if m.seek > 0.001 do fmt.sbprintf(&b, ":seek_point=%.3f", m.seek)
		switch {
		case m.v && a: fmt.sbprintf(&b, ":s=dv+da")
		case m.v:      fmt.sbprintf(&b, ":s=dv")
		case:          fmt.sbprintf(&b, ":s=da[ma%d];", k); continue
		}
		vl := fmt.tprintf("mv%d", k)
		if a {
			// 2 saídas: a de vídeo ganha nome p/ passar pela normalização
			fmt.sbprintf(&b, "[mvr%d][ma%d];[mvr%d]", k, k, k)
		} else {
			fmt.sbprintf(&b, ",")
		}
		switch m.rot {
		case 90:  strings.write_string(&b, "transpose=clock,")
		case 180: strings.write_string(&b, "hflip,vflip,")
		case 270: strings.write_string(&b, "transpose=cclock,")
		case:
			// Bug do FFmpeg: movie= ligado diretamente em scale= corrompe frames (faixas verdes)
			// quando a live muda de resolução no meio do arquivo (ex.: 640x1280 → 432x864).
			// Um filtro `null` (custo zero) antes do scale evita essa ligação direta.
			if m.w > 0 && m.h > 0 do strings.write_string(&b, "null,")
		}
		// CFR antes do trim: fontes VFR (gravação de tela) podem ficar ~0.5s sem frame novo;
		// sem fps= aqui, trim=t0:t1 descarta o frame visível em t0 e setpts=(PTS-STARTPTS)
		// puxa o clipe p/ trás, encurtando o vídeo e abrindo buraco preto antes do corte.
		fps := m.fps > 0 ? m.fps : 30
		if m.w > 0 && m.h > 0 {
			fmt.sbprintf(&b, "scale=%d:%d:force_original_aspect_ratio=decrease,pad=%d:%d:(ow-iw)/2:(oh-ih)/2:eval=frame,fps=%d", m.w, m.h, m.w, m.h, fps)
		} else {
			fmt.sbprintf(&b, "fps=%d", fps)
		}
		fmt.sbprintf(&b, "[%s];", vl)
	}
	return strings.to_string(b)
}
g_exp_pause_btn:  rl.Rectangle // rects dos botões do overlay (draw preenche, update lê)
g_exp_cancel_btn: rl.Rectangle

// dimensões de saída a partir da proporção do projeto (lado menor = 1080)
export_dims :: proc() -> (w, h: int) { return proj_w, proj_h } // resolução do projeto (Config. do Projeto)

// thread de fundo: lê o -progress do ffmpeg e atualiza export_pct; espera o fim
// a linha é do `-progress` (chave=valor em minúsculas, ex.: "frame=12", "speed=1.3x") e não
// uma mensagem de erro? As do ffmpeg vêm como "[libx264 @ ...] ..." ou texto corrido.
// (as chaves têm DÍGITO: o ffmpeg emite `stream_0_0_q=` em todo bloco de progresso, uma por
// stream de saída. Sem aceitar dígito, essa linha era classificada como erro e sobrescrevia
// o export_err a cada intervalo — o toast de falha mostrava "stream_0_0_q=29.0" no lugar da
// causa, e export_err_n > 0 ficava sempre verdadeiro.)
// atualiza export_pct a partir de uma linha `-progress`. Aceita out_time_us e
// out_time_ms (ffmpeg troca conforme a versão) e ignora N/A / parse falho.
export_apply_progress :: proc(s: string) -> bool {
	us_key :: "out_time_us="
	ms_key :: "out_time_ms="
	val: f64
	ok: bool
	if strings.has_prefix(s, us_key) {
		if v, p := strconv.parse_i64(s[len(us_key):]); p {
			val = f64(v) / 1e6
			ok = true
		}
	} else if strings.has_prefix(s, ms_key) {
		// ffmpeg: out_time_ms é o mesmo valor em microsegundos (nome legado)
		if v, p := strconv.parse_i64(s[len(ms_key):]); p {
			val = f64(v) / 1e6
			ok = true
		}
	} else {
		return false
	}
	if !ok || export_total <= 0 || val < 0 do return true
	export_pct = clamp(f32(val / f64(export_total)), 0, 1)
	return true
}

progress_line :: proc(s: string) -> bool {
	for c, i in s {
		if c == '=' do return i > 0
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_') do return false
	}
	return false
}

// linhas de rodapé do ffmpeg 7+ (thread do muxer). Não são a causa — a causa veio ANTES.
export_err_noise :: proc(s: string) -> bool {
	return strings.contains(s, "Terminating thread") ||
		strings.contains(s, "Task finished with error code") ||
		strings.contains(s, "Error muxing a packet") ||
		strings.contains(s, "Nothing was written into output file") ||
		strings.contains(s, "Error submitting a packet to the muxer")
}

export_worker :: proc() {
	buf: [4096]u8
	line: [512]u8
	ll := 0
	for {
		n, e := os.read(export_r, buf[:])
		if n > 0 {
			for k in 0 ..< n {
				ch := buf[k]
				if ch == '\n' {
					s := string(line[0:ll])
					if len(s) > 0 && s[len(s)-1] == '\r' do s = s[:len(s)-1] // Windows: -progress usa CRLF
					if export_apply_progress(s) {
						// out_time_* atualizou o %
					} else if !progress_line(s) {
						// decode quebrado na fonte (ver ARep): vale mesmo nas linhas de rodapé
						if strings.contains(s, "Invalid data found") do export_bad_data = true
						// guarda a PRIMEIRA linha útil: o ffmpeg 7+ termina com
						// "Terminating thread ... -22", que sobrescrevia a causa
						// ("non monotonically increasing dts", "height not divisible"...).
						if export_err_n == 0 && !export_err_noise(s) {
							n2 := min(len(s), len(export_err))
							copy(export_err[:], s[:n2]); export_err_n = n2
						}
					}
					ll = 0
				} else if ll < len(line) { line[ll] = ch; ll += 1 }
			}
		}
		if n <= 0 || e != nil do break
	}
	os.close(export_r)
	// o process_wait FECHA o handle: marca como inválido antes, para um cancelar/pausar
	// concorrente não operar sobre ele (ou sobre um PID já reciclado pelo Windows)
	sync.mutex_lock(&export_ps_mu); export_ps_ok = false; sync.mutex_unlock(&export_ps_mu)
	state, _ := os.process_wait(export_ps)
	export_ok = state.exited && state.exit_code == 0
	export_pct = 1
	if export_job != nil { win.CloseHandle(export_job); export_job = nil }
	intrinsics.atomic_store(&export_run, false)
}

// thread de fundo: lê os frames rgb24 da prévia (stdout) e publica em buffer duplo;
// a main sobe o último na textura. Termina no EOF (o ffmpeg fecha ao acabar).
export_preview_worker :: proc() {
	frame := make([]u8, PREV_BYTES); defer delete(frame)
	got := 0
	buf: [1 << 18]u8 // 256 KB: drena o pipe mais depressa que 1 frame (PREV_BYTES ~380 KB)
	for {
		n, e := os.read(export_prev_r, buf[:])
		if n > 0 {
			off := 0
			for off < n {
				take := min(PREV_BYTES - got, n - off)
				copy(frame[got:], buf[off:off+take])
				got += take; off += take
				if got == PREV_BYTES { // frame completo: publica no slot livre
					s := export_prev_wslot
					copy(s == 0 ? export_prev_a : export_prev_b, frame)
					intrinsics.atomic_store(&export_prev_pub, s)
					intrinsics.atomic_add(&export_prev_seq, 1)
					export_prev_wslot = 1 - s
					got = 0
				}
			}
		}
		if n <= 0 || e != nil do break
	}
	os.close(export_prev_r)
}

// acrescenta os fades de alpha da transição (dissolver) ao fim da cadeia do clip no export
// As DUAS rampas, encadeadas — não a maior das duas. O dissolver e o fade preto têm origens
// diferentes: o dissolver é CENTRADO no corte (começa em start2 = start - d/2) e o fade preto
// começa na borda do CLIPE. A prévia aplica os dois e MULTIPLICA (op = opacity × p × bfade);
// o export escolhia um `max` e emitia uma rampa só, então com dissolver + fade de entrada no
// mesmo clipe os dois caminhos divergiam muito (no instante do corte a prévia mostrava preto
// e o arquivo mostrava 50%). Dois `fade:alpha=1` em sequência multiplicam os fatores —
// conferido rodando o ffmpeg —, logo isto reproduz a composição do preview.
// O `enable` do fade preto de ENTRADA não é decoração: `fade=t=in:st=S` zera tudo que vem
// ANTES de S, e o lead-in do dissolver (o clipe aparece meio segundo antes do próprio start)
// cai justamente aí. Sem ele, um clipe com dissolver E fade de entrada sumia por completo na
// primeira metade do dissolver no arquivo, enquanto a prévia o mostrava surgindo — ela isenta
// o lead-in do fade preto (`if vt >= sg.start` no draw_seg_composited). Com `enable=gte(t,S)`
// o filtro fica em passagem antes de S, que é exatamente a isenção da prévia. Só faz sentido
// quando existe lead-in, daí o par com `din`.
export_trans_fades :: proc(fb: ^strings.Builder, start2, tend, din, dout: f32, sstart, send, vin, vout: f32) {
	if din  > 0.01 do fmt.sbprintf(fb, ",fade=t=in:st=%.3f:d=%.3f:alpha=1", start2, din)
	if dout > 0.01 do fmt.sbprintf(fb, ",fade=t=out:st=%.3f:d=%.3f:alpha=1", tend-dout, dout)
	if vin  > 0.01 {
		fmt.sbprintf(fb, ",fade=t=in:st=%.3f:d=%.3f:alpha=1", sstart, vin)
		if din > 0.01 do fmt.sbprintf(fb, ":enable='gte(t\\,%.3f)'", sstart)
	}
	if vout > 0.01 do fmt.sbprintf(fb, ",fade=t=out:st=%.3f:d=%.3f:alpha=1", send-vout, vout)
}

// Wipe de tinta/fumaça (Filmora): limiar sobre luma orgânica. invert=true = clipe que SAI.
// CUSTO: `geq` interpreta a expressão POR PIXEL — a 1080p isso é ~2M evals/frame e o
// dissolve orgânico travava o export mesmo limitado ao corte (a 2ª transição do
// capitalismo, 1.2s, ainda engasgava). A tinta é de manchas GRANDES: calcula a máscara
// a 1/GHOST_MASK_DIV da resolução (64× menos pixels com DIV=8), sobe com bilinear e
// aplica via alphamerge (C nativo). O RGB do clipe fica em full-res. Fora do corte,
// `trim` no ramo da máscara faz o geq nem ver os outros frames (o `enable` do geq
// neste ffmpeg às vezes não pula o trabalho). persist = overlay sem duração: máscara
// o clipe todo, ainda em miniatura. `tag` distingue labels se o mesmo clipe ganha
// máscara de entrada E de saída. fw/fh = tamanho ATUAL do stream (segW×segH ou
// canvas do texto) p/ o scale de volta casar pixel a pixel com o ramo RGB.
//
// NÃO baixar GHOST_MASK_DIV abaixo de 8: DIV=1 (full-res) e DIV=2 ainda travavam.
GHOST_MASK_DIV :: 8

ghost_mask_dims :: proc(fw, fh: int) -> (mw, mh, ow, oh: int) {
	mw = max(fw / GHOST_MASK_DIV, 2)
	mh = max(fh / GHOST_MASK_DIV, 2)
	mw -= mw % 2; mh -= mh % 2
	if mw < 2 do mw = 2
	if mh < 2 do mh = 2
	ow = max(fw, 2); oh = max(fh, 2)
	ow -= ow % 2; oh -= oh % 2
	return
}

export_ghost_mask :: proc(fb: ^strings.Builder, start2, d: f32, persist: bool, invert: bool, tag, fw, fh: int) {
	P: string
	du := max(d, 0.001)
	if persist {
		P = "0.50"
	} else {
		P = fmt.tprintf("min(1\\,max(0\\,(T-%.3f)/%.3f))", start2, du)
	}
	// X/Y * DIV: a máscara é miniatura; sem isso as manchas incham DIV vezes.
	k := GHOST_MASK_DIV
	ink := fmt.tprintf("(0.50+0.22*sin(X*%d*0.007+Y*%d*0.005)+0.18*sin(X*%d*0.013+2.5*sin(Y*%d*0.009))+0.14*sin(Y*%d*0.011+2.0*sin(X*%d*0.008))+0.12*sin((X*%d+40*sin(Y*%d*0.006))*0.016+Y*%d*0.010))",
		k, k, k, k, k, k, k, k, k)
	s :: 0.10
	Th := fmt.tprintf("((%s)*1.20-0.10)", P)
	U := fmt.tprintf("min(1\\,max(0\\,((%s)-((%s)-%.2f))/%.2f))", Th, ink, s, 2*s)
	M := fmt.tprintf("((%s)*(%s)*(3-2*(%s)))", U, U, U)
	if invert do M = fmt.tprintf("(1-(%s))", M)
	mw, mh, ow, oh := ghost_mask_dims(fw, fh)
	fmt.sbprintf(fb, ",format=rgba,split[gp%d][gw%d];", tag, tag)
	if persist {
		fmt.sbprintf(fb, "[gw%d]", tag)
	} else {
		fmt.sbprintf(fb, "[gw%d]trim=%.3f:%.3f,", tag, start2, start2+du)
	}
	fmt.sbprintf(fb, "scale=%d:%d:flags=fast_bilinear,format=gray,geq=lum='255*(%s)',scale=%d:%d:flags=bilinear,format=gray[gm%d];[gp%d][gm%d]alphamerge",
		mw, mh, M, ow, oh, tag, tag, tag)
}

// máscara geométrica (wipe / íris) — mesma pipeline barata do dissolve orgânico
// (miniatura + geq só no luma + alphamerge). invert = clipe que SAI.
export_wipe_mask :: proc(fb: ^strings.Builder, start2, d: f32, invert: bool, tag, fw, fh, mode: int) {
	du := max(d, 0.001)
	P := fmt.tprintf("min(1\\,max(0\\,(T-%.3f)/%.3f))", start2, du)
	M: string
	switch mode {
	case TRANS_WIPE_L: // B visível à esquerda
		M = fmt.tprintf("min(1\\,max(0\\,((%s)-(X/W))/0.04))", P)
	case TRANS_WIPE_R:
		M = fmt.tprintf("min(1\\,max(0\\,((X/W)-(1-(%s)))/0.04))", P)
	case TRANS_WIPE_U:
		M = fmt.tprintf("min(1\\,max(0\\,((%s)-(Y/H))/0.04))", P)
	case TRANS_WIPE_D:
		M = fmt.tprintf("min(1\\,max(0\\,((Y/H)-(1-(%s)))/0.04))", P)
	case TRANS_IRIS:
		M = fmt.tprintf("min(1\\,max(0\\,((%s)*hypot(0.5*(W/H)\\,0.5)-hypot((X/W-0.5)*(W/H)\\,Y/H-0.5))/0.04))", P)
	case TRANS_CLOCK:
		M = fmt.tprintf("min(1\\,max(0\\,((%s)-mod(atan2(Y/H-0.5\\,X/W-0.5)/PI/2+0.75\\,1))/0.02))", P)
	case:
		M = fmt.tprintf("min(1\\,max(0\\,((%s)-(X/W))/0.04))", P)
	}
	if invert do M = fmt.tprintf("(1-(%s))", M)
	mw, mh, ow, oh := ghost_mask_dims(fw, fh)
	fmt.sbprintf(fb, ",format=rgba,split[gp%d][gw%d];", tag, tag)
	fmt.sbprintf(fb, "[gw%d]trim=%.3f:%.3f,scale=%d:%d:flags=fast_bilinear,format=gray,geq=lum='255*(%s)',scale=%d:%d:flags=bilinear,format=gray[gm%d];[gp%d][gm%d]alphamerge",
		tag, start2, start2+du, mw, mh, M, ow, oh, tag, tag, tag)
}

export_emit_cut_mask :: proc(fb: ^strings.Builder, start2, d: f32, persist, invert: bool, tag, fw, fh, mode: int) {
	if mode == TRANS_GHOST || persist {
		export_ghost_mask(fb, start2, d, persist, invert, tag, fw, fh)
	} else {
		export_wipe_mask(fb, start2, d, invert, tag, fw, fh, mode)
	}
}

// x/y do overlay com deslize na janela da transição (0 = sem). px/py = transform do clipe.
export_overlay_xy :: proc(px, py, in_dx, in_dy, in_t0, in_d, out_dx, out_dy, out_t0, out_d: f32) -> (x, y: string) {
	x = fmt.tprintf("(main_w-overlay_w)/2+(%.4f)*main_w", px)
	y = fmt.tprintf("(main_h-overlay_h)/2+(%.4f)*main_h", py)
	if in_d > 0.01 {
		x = fmt.tprintf("%s+if(between(t\\,%.3f\\,%.3f)\\,(%.4f)*(1-(t-%.3f)/%.3f)*main_w\\,0)", x, in_t0, in_t0+in_d, in_dx, in_t0, in_d)
		y = fmt.tprintf("%s+if(between(t\\,%.3f\\,%.3f)\\,(%.4f)*(1-(t-%.3f)/%.3f)*main_h\\,0)", y, in_t0, in_t0+in_d, in_dy, in_t0, in_d)
	}
	if out_d > 0.01 {
		x = fmt.tprintf("%s+if(between(t\\,%.3f\\,%.3f)\\,(%.4f)*((t-%.3f)/%.3f)*main_w\\,0)", x, out_t0, out_t0+out_d, out_dx, out_t0, out_d)
		y = fmt.tprintf("%s+if(between(t\\,%.3f\\,%.3f)\\,(%.4f)*((t-%.3f)/%.3f)*main_h\\,0)", y, out_t0, out_t0+out_d, out_dy, out_t0, out_d)
	}
	return
}

export_shake_xy :: proc(x, y: string, t0, d: f32) -> (string, string) {
	if d <= 0.01 do return x, y
	nx := fmt.tprintf("%s+if(between(t\\,%.3f\\,%.3f)\\,0.045*sin(PI*(t-%.3f)/%.3f)*sin(t*62)*main_w\\,0)", x, t0, t0+d, t0, d)
	ny := fmt.tprintf("%s+if(between(t\\,%.3f\\,%.3f)\\,0.045*sin(PI*(t-%.3f)/%.3f)*cos(t*49)*main_h\\,0)", y, t0, t0+d, t0, d)
	return nx, ny
}

export_emit_spin :: proc(fb: ^strings.Builder, t0, d, sign: f32) {
	if d <= 0.01 do return
	fmt.sbprintf(fb, ",rotate=a='if(between(t\\,%.3f\\,%.3f)\\,%.4f*2*PI*(t-%.3f)/%.3f\\,0)':c=none:ow='rotw(a)':oh='roth(a)'",
		t0, t0+d, sign, t0, d)
}

export_emit_flip :: proc(fb: ^strings.Builder, t0, d: f32, outgoing: bool) {
	if d <= 0.01 do return
	// A: 1ª metade, largura = |cos(pi*p)|; B: 2ª metade, |cos(pi*(1-p))|
	if outgoing {
		fmt.sbprintf(fb, ",scale=w='max(2\\,trunc(iw*max(0.02\\,abs(if(lt(t\\,%.3f+%.3f/2)\\,cos(PI*(t-%.3f)/%.3f)\\,0)))/2)*2)':h=ih:eval=frame",
			t0, d, t0, d)
	} else {
		fmt.sbprintf(fb, ",scale=w='max(2\\,trunc(iw*max(0.02\\,abs(if(gte(t\\,%.3f+%.3f/2)\\,cos(PI*(1-(t-%.3f)/%.3f))\\,0)))/2)*2)':h=ih:eval=frame",
			t0, d, t0, d)
	}
}

export_emit_glitch :: proc(fb: ^strings.Builder, t0, d: f32) {
	if d <= 0.01 do return
	fmt.sbprintf(fb, ",rgbashift=rh='if(between(t\\,%.3f\\,%.3f)\\,18*sin((t-%.3f)*90)\\,0)':bv='if(between(t\\,%.3f\\,%.3f)\\,-14*cos((t-%.3f)*70)\\,0)'",
		t0, t0+d, t0, t0, t0+d, t0)
}

// janela [start2,tend] do overlay + o que as transições de EDIT tiram dela: corte seco
// (A some no corte, B só aparece nele) e estrobo (A nas fases pares, B nas ímpares).
// Mesmas regras de visibilidade da prévia (composite_video).
export_overlay_enable :: proc(start2, tend: f32, in_mode: int, in_t0, in_d: f32, out_mode: int, out_t0, out_d: f32) -> string {
	en := fmt.tprintf("between(t\\,%.3f\\,%.3f)", start2, tend)
	if in_d > 0.01 {
		t1 := in_t0 + in_d
		if trans_hard_cut(in_mode) {
			en = fmt.tprintf("%s*gte(t\\,%.3f)", en, in_t0 + in_d/2)
		} else if in_mode == TRANS_STROBE {
			en = fmt.tprintf("%s*(gte(t\\,%.3f)+lt(t\\,%.3f)*eq(mod(floor((t-%.3f)*%.0f)\\,2)\\,1))", en, t1, t1, in_t0, EDIT_STROBE_HZ)
		}
	}
	if out_d > 0.01 {
		if trans_hard_cut(out_mode) {
			en = fmt.tprintf("%s*lt(t\\,%.3f)", en, out_t0 + out_d/2)
		} else if out_mode == TRANS_STROBE {
			en = fmt.tprintf("%s*(lt(t\\,%.3f)+gte(t\\,%.3f)*eq(mod(floor((t-%.3f)*%.0f)\\,2)\\,0))", en, out_t0, out_t0, out_t0, EDIT_STROBE_HZ)
		}
	}
	return en
}

// trecho (em tempo de timeline) em que o efeito vale p/ este papel. B no corte seco começa
// UM QUADRO antes do corte: os quadros dele caem em start2 + n/30 e, se o corte não cai
// nessa grade, o quadro que o overlay mostra NO corte tem carimbo um pouco antes dele —
// fora da janela, B aparecia nítido justo no quadro do impacto. Nesse quadro extra o
// tempo trava no corte (tk): B sai no PICO, não com o k de antes do corte.
export_edit_span :: proc(mode: int, t0, d: f32, incoming: bool) -> (a, b, tk: f32) {
	lo, hi := edit_role_span(mode, incoming)
	a = t0 + lo*d; b = t0 + hi*d; tk = -1
	if incoming && trans_hard_cut(mode) { tk = a; a -= 1.0/30 }
	return
}

// intensidade k(t) da transição de edit (edit_k) como expressão do ffmpeg; tk >= 0 trava
// o tempo em no mínimo tk (ver export_edit_span)
export_edit_k :: proc(t0, d, tk: f32) -> string {
	tt := tk >= 0 ? fmt.tprintf("max(t\\,%.3f)", tk) : "t"
	return fmt.tprintf("(1-abs(2*(%s-%.3f)/%.3f-1))", tt, t0, d)
}

// efeitos de PIXEL da transição de edit num papel do clipe (A sai / B entra), no quadro
// segW×segH ANTES da rotação — a prévia aplica no shader em coords locais da região:
// desfoque em degraus (boxblur+enable), pixelizar (scale p/ blocos + volta em neighbor)
// e negativo (negate+enable). Os instantes vêm de edit_fx, a mesma conta da prévia.
export_emit_edit_px :: proc(fb: ^strings.Builder, mode: int, t0, d: f32, incoming: bool, segW, segH: int) {
	if d <= 0.01 || !trans_is_edit(mode) do return
	a, b, tk := export_edit_span(mode, t0, d, incoming)
	// desfoque/negativo: varre a janela e emite um filtro por trecho de valor constante
	STEP :: f32(0.001)
	cur_blur := f32(0); cur_neg := false; seg0 := a
	flush :: proc(fb: ^strings.Builder, blur: f32, neg: bool, x0, x1: f32, segW, segH: int) {
		if x1 - x0 < 0.0005 do return
		if blur > 0 {
			r := int(math.round(blur * EDIT_BLUR_MAX * f32(segW)))
			r = clamp(r, 1, max(1, min(segW, segH)/2 - 1))
			// cr em px do plano de croma (metade no yuv420p, inteiro no RGB): mesmo raio na imagem
			fmt.sbprintf(fb, ",boxblur=lr=%d:lp=1:cr=%d/hsub:enable='gte(t\\,%.3f)*lt(t\\,%.3f)'", r, r, x0, x1)
		}
		if neg do fmt.sbprintf(fb, ",negate=enable='gte(t\\,%.3f)*lt(t\\,%.3f)'", x0, x1)
	}
	n := int(math.ceil((b - a)/STEP))
	for s in 0 ..= n {
		last := s == n
		tt := min(a + f32(s)*STEP, b)
		e := edit_fx(mode, edit_k((max(tt, tk) - t0)/d))
		if last || e.blur != cur_blur || e.neg != cur_neg {
			// o último trecho fecha um pouco depois de `b` p/ o lt() incluir o quadro do fim
			flush(fb, cur_blur, cur_neg, seg0, last ? b + 0.002 : tt, segW, segH)
			cur_blur = e.blur; cur_neg = e.neg; seg0 = tt
		}
		if last do break
	}
	if mode == TRANS_PIXEL {
		K := export_edit_k(t0, d, tk)
		nx := fmt.tprintf("floor(%.0f*pow(%.0f\\,1-%s)+0.5)", EDIT_PIX_MIN, EDIT_PIX_RATIO, K)
		ny := fmt.tprintf("max(1\\,floor(%s*%.5f+0.5))", nx, f32(segH)/f32(max(segW, 1)))
		fmt.sbprintf(fb, ",scale=w='if(between(t\\,%.3f\\,%.3f)\\,%s\\,iw)':h='if(between(t\\,%.3f\\,%.3f)\\,%s\\,ih)':eval=frame,scale=%d:%d:flags=neighbor",
			a, b, nx, a, b, ny, segW, segH)
	}
}

// ESCALA da transição de edit (zoom punch / esticar / soco do negativo): 1 fora da janela
export_emit_edit_scale :: proc(fb: ^strings.Builder, mode: int, t0, d: f32, incoming, allow_sx: bool) {
	if d <= 0.01 || !trans_is_edit(mode) do return
	e := edit_fx(mode, 1) // coeficientes: escala = 1 + (pico-1)*k²
	cs := e.scl - 1; cx := allow_sx ? e.sx - 1 : 0
	if cs < 0.001 && cx < 0.001 do return
	a, b, tk := export_edit_span(mode, t0, d, incoming)
	K := export_edit_k(t0, d, tk)
	sw := fmt.tprintf("if(between(t\\,%.3f\\,%.3f)\\,(1+%.4f*pow(%s\\,2))*(1+%.4f*pow(%s\\,2))\\,1)", a, b, cs, K, cx, K)
	sh := fmt.tprintf("if(between(t\\,%.3f\\,%.3f)\\,1+%.4f*pow(%s\\,2)\\,1)", a, b, cs, K)
	fmt.sbprintf(fb, ",scale=w='max(2\\,trunc(iw*%s))':h='max(2\\,trunc(ih*%s))':eval=frame", sw, sh)
}

export_emit_zoom_out :: proc(fb: ^strings.Builder, t0, d: f32, grow: bool) {
	if d <= 0.01 do return
	if grow {
		fmt.sbprintf(fb, ",scale=w='max(2\\,trunc(iw*(1+0.85*min(1\\,max(0\\,(t-%.3f)/%.3f))))/2)*2':h='max(2\\,trunc(ih*(1+0.85*min(1\\,max(0\\,(t-%.3f)/%.3f))))/2)*2':eval=frame",
			t0, d, t0, d)
	} else {
		fmt.sbprintf(fb, ",scale=w='max(2\\,trunc(iw*(1.85-0.85*min(1\\,max(0\\,(t-%.3f)/%.3f))))/2)*2':h='max(2\\,trunc(ih*(1.85-0.85*min(1\\,max(0\\,(t-%.3f)/%.3f))))/2)*2':eval=frame",
			t0, d, t0, d)
	}
}

// TREMO do Pan & Zoom: o zoompan amostra nearest-neighbor em coords inteiras. O preview
// é bilinear na GPU (float) → suave. Este ffmpeg NÃO tem zoompan:interp=linear.
// Cadeia: upsample da fonte (gbrp+lanczos) → zoompan num box MAIOR → lanczos desce.
// O downsample é o que some o salto de 1 px (vira subpixel). Sem ele, mesmo com 2×
// na fonte, o arquivo ainda treme — o zoompan entregava o frame final em nearest.
// NÃO baixar ZOOM_PAN_OUT abaixo de 2. SUPER=4 nas imagens (Ken Burns em JPEG);
// vídeo fica em 2× na fonte p/ não virar 8K por frame. Teto 8K no upsample.
ZOOM_PAN_SUPER :: 4
ZOOM_PAN_OUT   :: 2
ZOOM_PAN_MAX   :: 8192

zoompan_in_mul :: proc(is_img: bool, iw, ih: int) -> int {
	want := is_img ? ZOOM_PAN_SUPER : 2
	if want < 2 do want = 2
	if iw > 0 && ih > 0 {
		for want > 2 && (iw*want > ZOOM_PAN_MAX || ih*want > ZOOM_PAN_MAX) do want = 2
	}
	return want
}

zoompan_out_wh :: proc(segW, segH: int) -> (w, h: int) {
	w = max(segW * ZOOM_PAN_OUT, 2)
	h = max(segH * ZOOM_PAN_OUT, 2)
	w -= w % 2; h -= h % 2
	if w < 2 do w = 2
	if h < 2 do h = 2
	return
}

zoompan_presample :: proc(mul := ZOOM_PAN_SUPER) -> string {
	return fmt.tprintf("format=gbrp,scale=iw*%d:ih*%d:flags=lanczos,zoompan=", mul, mul)
}

// Pan & Zoom no export: NÃO usar o filtro `zoompan` (nearest 14 MP/frame).
// scale=eval=frame + crop x/y, mas NUNCA no tamanho final:
//   1. JPEG: upsample 2× UMA vez (gbrp+lanczos) ANTES do loop — barato
//   2. anima num box 2× (ZOOM_PAN_OUT) com crop trunc em 1 px desse grid
//   3. lanczos desce p/ o dest — é o que some o salto (vira subpixel)
// O tremor do export rápido vinha de trunc(.../2)*2 (salto de 2 px) + fast_bilinear.
export_still_supersample :: proc(vw, vh: int) -> string {
	mul := zoompan_in_mul(true, vw, vh)
	if mul < 2 do mul = 2
	if mul > 2 do mul = 2 // 4× no loop era 14 MP/frame; 2× uma vez + dest 2× basta
	return fmt.tprintf("format=gbrp,scale=iw*%d:ih*%d:flags=lanczos", mul, mul)
}

export_emit_kenburns :: proc(fb: ^strings.Builder, i, segW, segH: int, hd, start2: f32, pix: string) {
	sg := segs[i]
	ax, ay, aw, ah := crop_norm(sg.crop_x,  sg.crop_y,  sg.crop_w,  sg.crop_h)
	bx, by, bw, bh := crop_norm(sg.crop2_x, sg.crop2_y, sg.crop2_w, sg.crop2_h)
	kh := aw > 0.0001 ? ah/aw : f32(1)
	padf := ""
	za, zb := aw, bw
	xa, xb := ax, bx
	ya, yb := ay, by
	if kh > 1.002 {
		padf = fmt.tprintf(",pad=w=iw:h=ih*%.6f:x=0:y=0", kh)
		ya = ay/kh; yb = by/kh
	} else if kh < 0.998 {
		padf = fmt.tprintf(",pad=w=iw/%.6f:h=ih:x=0:y=0", kh)
		za = ah; zb = bh
		xa = ax*kh; xb = bx*kh
	}
	Ls := fmt.tprintf("clip((n/30-%.4f)/%.4f\\,0\\,1)", f64(hd), f64(max(sg.dur, 0.0001)))
	Ss := fmt.tprintf("(%s*%s*(3-2*%s))", Ls, Ls, Ls)
	frac := fmt.tprintf("(%.6f+(%.6f)*%s)", za, zb-za, Ss)
	ow, oh := zoompan_out_wh(segW, segH)
	fmt.sbprintf(fb, ",fps=30%s,format=gbrp,scale=w='max(2\\,trunc(%d/%s))':h='max(2\\,trunc(%d/%s))':eval=frame:flags=bilinear,crop=%d:%d:x='trunc((%.6f+(%.6f)*%s)*iw)':y='trunc((%.6f+(%.6f)*%s)*ih)',scale=%d:%d:flags=lanczos,setpts=PTS+%.3f/TB,format=%s",
		padf, ow, frac, oh, frac, ow, oh, xa, xb-xa, Ss, ya, yb-ya, Ss, segW, segH, start2, pix)
}

// EFEITOS DE COR no export: espelha o BULGE_FS (brilho/contraste/saturação -> eq; visual
// P&B/sépia/inverter -> hue/colorchannelmixer/negate; vinheta -> vignette). Aproxima o
// preview (não é pixel-exato, mas visualmente consistente). Nada é adicionado se neutro.
export_color_filters :: proc(fb: ^strings.Builder, sg: Seg) {
	if sg.anim.curves[5].n+sg.anim.curves[6].n+sg.anim.curves[7].n > 0 {
        fmt.sbprintf(fb,",eq=brightness='%s':contrast='1+%s':saturation='1+%s':eval=frame",key_expr(sg,5),key_expr(sg,6),key_expr(sg,7))
    } else if abs(sg.fx_bright) > 0.001 || abs(sg.fx_contrast) > 0.001 || abs(sg.fx_satur) > 0.001 {
		fmt.sbprintf(fb, ",eq=brightness=%.4f:contrast=%.4f:saturation=%.4f", sg.fx_bright, 1+sg.fx_contrast, 1+sg.fx_satur)
	}
	if abs(sg.fx_temp) > 0.001 { // temperatura: desloca vermelho/azul (aproxima o shader)
		fmt.sbprintf(fb, ",colorbalance=rm=%.3f:bm=%.3f", sg.fx_temp*0.3, -sg.fx_temp*0.3)
	}
	switch int(sg.fx_look + 0.5) {
	case 1: fmt.sbprintf(fb, ",hue=s=0") // P&B
	case 2: fmt.sbprintf(fb, ",colorchannelmixer=0.393:0.769:0.189:0:0.349:0.686:0.168:0:0.272:0.534:0.131") // sépia
	case 3: fmt.sbprintf(fb, ",negate") // inverter
	}
	if sg.fx_vignette > 0.001 {
		// vinheta do ffmpeg: ângulo maior = escurece mais. Mapeia 0..1 -> ~PI/6..PI/2.5.
		fmt.sbprintf(fb, ",vignette=angle=%.4f", 0.52 + sg.fx_vignette*0.74)
	}
}

// Mesmo intervalo inclusivo no filtro e no overlay, sem remover quadros
// do ramo secundário nem alterar os tempos usados pelo rastreamento.
export_fx_enable :: proc(e: FxSeg) -> string {
	return fmt.tprintf("enable='between(t\\,%.3f\\,%.3f)'", e.start, e.start + e.dur)
}

// filtro de um clipe de EFEITO DE FAIXA (já com o pad de entrada impresso). Sem geq RGB —
// isso travava o export (ver t_assert_geq_barato). Distortion com mapa vai por outro ramo.
export_emit_track_fx :: proc(fb: ^strings.Builder, e: FxSeg, k, W, H: int) {
	gate := export_fx_enable(e)
	if e.kind == FX_BLUR_PART && e.motion_n > 0 { motion_export(fb, e, k, W, H, gate); return }
	amt := clamp(e.amount, 0, 1)
	switch e.kind {
	case FX_DISTORT: // fallback (mapa falhou): aproximação por lente
		cx := clamp(0.5+e.cx, 0, 1); cy := clamp(0.5+e.cy, 0, 1)
		fmt.sbprintf(fb, "lenscorrection=cx=%.4f:cy=%.4f:k1=%.4f:k2=0:i=bilinear", cx, cy, -e.amount*0.4)
	case FX_RGB:
		off := fx_rgb_offset(e); rh := off[0]*f32(W); rv := off[1]*f32(H)
		fmt.sbprintf(fb, "rgbashift=rh=%.1f:rv=%.1f:bh=%.1f:bv=%.1f", rh, rv, -rh, -rv)
	case FX_PIXEL:
		bs := 2.5 + amt*40 // bloco ~2.5..42 px
		fmt.sbprintf(fb, "scale=w=max(2\\,trunc(iw/%.2f/2)*2):h=max(2\\,trunc(ih/%.2f/2)*2):flags=neighbor,scale=%d:%d:flags=neighbor", bs, bs, W, H)
	case FX_BLUR:
		r := amt * 0.10 * f32(min(W, H))
		fmt.sbprintf(fb, "boxblur=lr=%.1f:lp=3:cr=%.1f:cp=3", r, r/2)
	case FX_BLUR_PART: // recorta a região, desfoca, cola de volta (sem geq RGB)
		r := amt * 0.10 * f32(min(W, H))
		cx := clamp(0.5+e.cx, 0, 1); cy := clamp(0.5+e.cy, 0, 1)
		rad := e.radius <= 0 ? f32(0.22) : clamp(e.radius, 0.05, 1)
		if e.angle < 0.5 { // quadrado: crop + overlay
			side := int(2*rad*f32(H) + 0.5); if side < 2 do side = 2; side -= side % 2
			cw := min(side, W); ch := min(side, H); cw -= cw % 2; ch -= ch % 2
			if cw < 2 do cw = 2; if ch < 2 do ch = 2
			ox := int(cx*f32(W) - f32(cw)/2 + 0.5); oy := int(cy*f32(H) - f32(ch)/2 + 0.5)
			ox = clamp(ox, 0, max(0, W-cw)); oy = clamp(oy, 0, max(0, H-ch))
			fmt.sbprintf(fb, "split[bpA%d][bpB%d];[bpB%d]boxblur=lr=%.1f:lp=3:cr=%.1f:cp=3:%s[bpBb%d];[bpBb%d]crop=%d:%d:%d:%d[bpC%d];[bpA%d][bpC%d]overlay=%d:%d",
				k, k, k, r, r/2, gate, k, k, cw, ch, ox, oy, k, k, k, ox, oy)
		} else { // círculo: blur full + máscara luma (geq só no gray, miniatura)
			mw, mh, ow, oh := ghost_mask_dims(W, H)
			M := fmt.tprintf("min(1\\,max(0\\,(%.4f-hypot((X/W-%.4f)*(W/H)\\,Y/H-%.4f))/0.03))", rad, cx, cy)
			fmt.sbprintf(fb, "split[bpA%d][bpB%d];[bpB%d]boxblur=lr=%.1f:lp=3:cr=%.1f:cp=3:%s,format=rgba,split[bpR%d][bpW%d];[bpW%d]scale=%d:%d:flags=fast_bilinear,format=gray,geq=lum='255*(%s)':%s,scale=%d:%d:flags=bilinear,format=gray[bpM%d];[bpR%d][bpM%d]alphamerge[bpC%d];[bpA%d][bpC%d]overlay=0:0",
				k, k, k, r, r/2, gate, k, k, k, mw, mh, M, gate, ow, oh, k, k, k, k, k, k)
		}
	case FX_GRAIN:
		s := 1.0 + amt*48
		fmt.sbprintf(fb, "noise=alls=%.0f:allf=t+u", s)
	case FX_MIRROR:
		if e.angle < 0.5 {
			fmt.sbprintf(fb, "crop=iw/2:ih:0:0,split[fxL%d][fxR%d];[fxR%d]hflip[fxRf%d];[fxL%d][fxRf%d]hstack", k, k, k, k, k, k)
		} else {
			fmt.sbprintf(fb, "crop=iw:ih/2:0:0,split[fxT%d][fxB%d];[fxB%d]vflip[fxBf%d];[fxT%d][fxBf%d]vstack", k, k, k, k, k, k)
		}
	case FX_SHARP:
		fmt.sbprintf(fb, "unsharp=5:5:%.2f:5:5:0", amt*2.0)
	case FX_SPOT:
		cx := clamp(0.5+e.cx, 0, 1); cy := clamp(0.5+e.cy, 0, 1)
		fmt.sbprintf(fb, "vignette=angle=%.4f:x0=w*%.4f:y0=h*%.4f:mode=forward", 0.40+amt*0.90, cx, cy)
	case FX_SHAKE:
		amp := amt * 28 // pixels
		hz := e.speed <= 0 ? f32(8) : e.speed
		fmt.sbprintf(fb, "scale=iw*1.14:ih*1.14,crop=%d:%d:x='(in_w-out_w)/2+%.1f*sin(2*PI*t*%.2f)':y='(in_h-out_h)/2+%.1f*cos(2*PI*t*%.2f)'",
			W, H, amp, hz, amp, hz)
	case FX_POSTER:
		step := max(8, 256 / (2 + int(amt*10 + 0.5))) // 8..128
		fmt.sbprintf(fb, "lutrgb=r='trunc(val/%d)*%d':g='trunc(val/%d)*%d':b='trunc(val/%d)*%d'", step, step, step, step, step, step)
	case FX_INVERT:
		fmt.sbprintf(fb, "negate=%s", gate)
	case FX_WAVE:
		amp := amt * 18
		hz := e.speed <= 0 ? f32(2) : e.speed
		fmt.sbprintf(fb, "scale=iw*1.12:ih*1.08,crop=%d:%d:x='(in_w-out_w)/2+%.1f*sin(2*PI*Y/48+2*PI*t*%.2f)':y='(in_h-out_h)/2'",
			W, H, amp, hz)
	case FX_HUE:
		fmt.sbprintf(fb, "hue=h=%.1f", amt*360)
	case FX_GLOW:
		fmt.sbprintf(fb, "split[glA%d][glB%d];[glB%d]boxblur=%.1f:1:%s[glBb%d];[glA%d][glBb%d]blend=all_mode=screen:all_opacity=%.2f",
			k, k, k, 4.0+amt*10, gate, k, k, k, 0.28+amt*0.55)
	case FX_KALEIDO:
		fmt.sbprintf(fb, "crop=iw/2:ih/2:iw/4:ih/4,split[ka%d][kb%d];[kb%d]hflip[kbh%d];[ka%d][kbh%d]hstack[ktop%d];[ktop%d]split[kt%d][kb2%d];[kb2%d]vflip[kbv%d];[kt%d][kbv%d]vstack,scale=%d:%d",
			k, k, k, k, k, k, k, k, k, k, k, k, k, k, W, H)
	case FX_SCAN:
		hh := max(2, H / (4 + int(amt*12 + 0.5)))
		hh -= hh % 2
		if hh < 2 do hh = 2
		fmt.sbprintf(fb, "scale=%d:%d:flags=neighbor,scale=%d:%d:flags=neighbor,eq=brightness=%.2f", W, hh, W, H, -amt*0.08)
	case FX_EDGE:
		fmt.sbprintf(fb, "edgedetect=low=%.2f:high=%.2f:mode=colormix", 0.05+amt*0.15, 0.18+amt*0.40)
	case FX_CHROMA:
		// aplicado no segmento (antes do overlay) — ver export_chroma_for_seg. Aqui é no-op.
		fmt.sbprintf(fb, "copy")
	case:
		fmt.sbprintf(fb, "copy")
	}
	// Noise e vignette dependem dos quadros anteriores. Nos filtros compostos
	// sem suporte a enable, limitamos apenas as etapas compatíveis.
	switch e.kind {
	case FX_DISTORT, FX_RGB, FX_BLUR, FX_SHARP, FX_POSTER, FX_HUE, FX_EDGE, FX_GLOW, FX_SCAN:
		fmt.sbprintf(fb, ":%s", gate)
	}
}

// trilha de vídeo MAIS ALTA (maior índice) coberta pelo efeito em `t`. O chroma key
// só keya ESSA trilha — o fundo nas de baixo fica intacto. Efeitos e clipes são
// exclusivos na mesma trilha, então o chroma vive numa trilha ACIMA do green screen.
chroma_target_track :: proc(e: FxSeg, t: f32) -> int {
	best := -1
	for i in 0 ..< nsegs {
		sg := segs[i]
		if is_audio_track(sg.track) || sg.track > e.track do continue
		if t < sg.start || t >= sg.start + sg.dur do continue
		if !seg_ready(i) do continue
		c := seg_src(i)
		if c.is_text || c.is_audio do continue
		if sg.track > best do best = sg.track
	}
	return best
}

// chroma que rege o segmento i (overlap temporal; trilha do efeito >= trilha do clipe;
// e este clipe é o alvo = topmost sob o efeito).
export_chroma_for_seg :: proc(si: int) -> (FxSeg, bool) {
	sg := segs[si]
	if is_audio_track(sg.track) do return {}, false
	best := -1
	for k in 0 ..< nfx {
		e := fxsegs[k]
		if e.kind != FX_CHROMA || e.track < sg.track || track_hidden[e.track] do continue // olho fechado: sem chroma
		t0 := max(e.start, sg.start)
		t1 := min(e.start + e.dur, sg.start + sg.dur)
		if t1 - t0 <= 0.001 do continue
		mid := (t0 + t1) * 0.5
		if chroma_target_track(e, mid) != sg.track do continue
		best = k
	}
	if best < 0 do return {}, false
	return fxsegs[best], true
}

// mapeia amount/radius do FxSeg p/ similarity/blend do chromakey (yuv=1 casa melhor
// com chroma real de câmera do que distância RGB pura).
export_emit_chroma :: proc(fb: ^strings.Builder, e: FxSeg) {
	sim := 0.04 + clamp(e.amount, 0, 1) * 0.46
	bl  := clamp(e.radius <= 0 ? f32(0.20) : e.radius, 0, 1) * 0.28
	col := e.angle < 0.5 ? "0x00FF00" : "0x0000FF"
	fmt.sbprintf(fb, ",chromakey=%s:%.4f:%.4f:1", col, sim, bl) // yuv=1
}

// dimensões (pares) do segmento após escala no export — MESMA fórmula usada ao montar o
// filtro; extraída p/ gerar os mapas do bulge com o tamanho exato do stream no remap.
seg_export_dims :: proc(i, W, H: int) -> (int, int) {
	sg := segs[i]
	sc := sg.scale <= 0 || sg.anim.curves[0].n>0 ? f32(1) : sg.scale
	_, _, crw, crh := seg_crop(i)
	crop_aspect := (crw * clip_ar(&clips[sg.src])) / crh // aspecto em pixels da região (frações × aspecto da fonte)
	fitW := min(f32(W), f32(H)*crop_aspect); fitH := fitW/crop_aspect
	segW := int(fitW*sc + 0.5); segH := int(fitH*sc + 0.5)
	segW -= segW%2; segH -= segH%2
	if segW < 2 do segW = 2
	if segH < 2 do segH = 2
	return segW, segH
}

// scale só quando o tamanho muda. Fonte já no tamanho do box = 0 trabalho (o caminho
// comum: 1080p no projeto 1080p). Média/Baixa usa fast_bilinear; Alta deixa o default.
export_scale_clause :: proc(segW, segH, src_w, src_h: int, cropped: bool) -> string {
	if !cropped && src_w >= 2 && src_h >= 2 && src_w == segW && src_h == segH do return ""
	if export_qual == .High do return fmt.tprintf(",scale=%d:%d", segW, segH)
	return fmt.tprintf(",scale=%d:%d:flags=fast_bilinear", segW, segH)
}

// concat exige TODOS os pedaços com o mesmo WxH. Nunca pular scale/pad com base no
// probe: vw/vh da fonte pode divergir do que o ffmpeg decodifica (rotação, 720 vs
// 640 no canvas Custom) e o concat morre com "Input link in0:v0 parameters do not match".
// force_original_aspect_ratio=decrease + pad = letterbox, igual ao preview.
export_concat_fit :: proc(fb: ^strings.Builder, segW, segH, W, H: int) {
	flags := export_qual == .High ? "" : ":flags=fast_bilinear"
	fmt.sbprintf(fb, ",scale=%d:%d:force_original_aspect_ratio=decrease%s", segW, segH, flags)
	fmt.sbprintf(fb, ",pad=%d:%d:(ow-iw)/2:(oh-ih)/2:color=black", W, H)
}

// clipe que PRECISA do canvas+overlay (PiP, fade, transição, texto, efeitos…).
export_seg_needs_compose :: proc(i: int) -> bool {
	if canvas_blur do return true
	sg := segs[i]
	c := &clips[sg.src]
	if c.is_text do return true
	if fx_any(sg) do return true
    if sg.motion_n > 0 || key_any(sg.anim) do return true
	if abs(sg.px) > 0.001 || abs(sg.py) > 0.001 || abs(sg.rot) > 0.5 do return true
	// escala != 100%: o caminho direto encaixa tudo no canvas inteiro (concat_fit W×H) e a
	// escala sumia do arquivo — menor tem de sobrar borda, maior tem de cortar no overlay
	sc := sg.scale <= 0 ? f32(1) : sg.scale
	if abs(sc - 1) > 0.001 do return true
	op := sg.opacity
	if op < 0.999 do return true
	if sg.vfin > 0.01 || sg.vfout > 0.01 do return true
	if seg_trans(i) > 0.01 || trans_is_mask(sg.trans_mode) do return true
	return false
}

// recorte simples em sequência (cortar/juntar, sem PiP): dá p/ concat sem gerar um
// 1080p preto de duração inteira e overlayar cada clipe nele — isso era o maior
// custo do filtergraph no caso mais comum.
export_direct_plan :: proc(idxs: ^[MAX_SEGS]int, seg_inp: []int) -> (n: int, ok: bool) {
	if nfx > 0 do return 0, false
	n = 0
	for i in 0 ..< nsegs {
		if !seg_ready(i) do continue
		c := &clips[segs[i].src]
		if c.is_audio || segs[i].aonly do continue
		if track_hidden[segs[i].track] do continue
		// legendas/texto: seg_inp fica -1 (PNGs em cap_ovs). Tem de recusar o caminho
		// direto ANTES de pular pelo inp — senão o vídeo simples ia sozinho e as falas
		// sumiam do arquivo.
		if export_seg_needs_compose(i) do return 0, false
		if i >= len(seg_inp) || seg_inp[i] < 0 do continue
		if export_frame(segs[i].start + segs[i].dur) <= export_frame(segs[i].start) do return 0, false
		idxs[n] = i
		n += 1
	}
	if n == 0 do return 0, false
	for a in 1 ..< n { // insertion sort por start
		x := idxs[a]
		j := a
		for j > 0 && segs[idxs[j - 1]].start > segs[x].start {
			idxs[j] = idxs[j - 1]
			j -= 1
		}
		idxs[j] = x
	}
	for a in 1 ..< n {
		prev := segs[idxs[a - 1]]
		if export_frame(segs[idxs[a]].start) < export_frame(prev.start + prev.dur) do return 0, false
	}
	return n, true
}

// JPEG/PNG: 1 frame no demuxer. O filtro `loop` clona DEPOIS do scale (1 decode, 1 scale).
// `-loop 1 -framerate 30 -t DUR` no -i redecodificava o JPEG a cada frame E em TODOS os
// inputs em paralelo (o concat só consome 1): CPU a 100% em libjpeg, NVENC ocioso.
export_still_loop :: proc(dur: f32) -> string {
	if dur < 0.001 do return ""
	return fmt.tprintf(",loop=-1:size=1:start=0,trim=0:%.3f,setpts=PTS-STARTPTS", dur)
}

// stderr do ffmpeg é falha do NVENC (não do filtergraph)? Só aí vale cair p/ CPU.
// Concat/SAR/"No such filter" com GPU ligada NÃO é a placa — desligar nvenc_ok
// deixava o checkbox morto o resto da sessão e o slideshow ia em libx264.
export_err_is_nvenc :: proc(s: string) -> bool {
	return strings.contains(s, "nvenc") || strings.contains(s, "NVENC") ||
		strings.contains(s, "nvcuda") || strings.contains(s, "OpenEncodeSession") ||
		strings.contains(s, "No NVENC capable") || strings.contains(s, "Cannot load nvcuda")
}

// cadeia de um clipe no caminho direto: trim + (crop) + (scale) + fps 30 + pad no canvas.
// setpts zera (concat não usa tempo absoluto). Sem overlay, sem rgba.
export_emit_direct_clip :: proc(fb: ^strings.Builder, i, W, H: int, seg_inp: []int) {
	sg := segs[i]
	cc := &clips[sg.src]
	sp := sg.speed <= 0 ? 1 : sg.speed
	segW, segH := seg_export_dims(i, W, H)
	t0, t1, _, _ := seg_src_span(i, 0, 0)
	still := cc.is_img || exp_still[i]
	if still {
		// 1 frame: crop/scale UMA vez, depois clona. trim na fonte de 1/30s perderia
		// a duração; o still_loop no fim segura sg.dur @ 30fps.
		// O 1º filtro NÃO pode vir com vírgula à frente: se scale for no-op
		// (fonte == canvas) `[0:v],fps=30` vira filtro vazio e o ffmpeg aborta.
		strings.write_string(fb, exp_vin(seg_inp[i]))
		if sg.zoom_anim {
			// 2× UMA vez, depois clona, depois anima — sem reescalar 14 MP/frame
			fmt.sbprintf(fb, "%s", export_still_supersample(int(cc.vw), int(cc.vh)))
			strings.write_string(fb, export_still_loop(sg.dur))
			export_emit_kenburns(fb, i, segW, segH, 0, 0, "yuv420p")
			export_concat_fit(fb, W, H, W, H)
			fmt.sbprintf(fb, ",setsar=1")
			return
		}
		fmt.sbprintf(fb, "format=yuv420p")
		if seg_cropped(i) {
			crx, cry, crw, crh := seg_crop(i)
			fmt.sbprintf(fb, ",crop=iw*%.5f:ih*%.5f:iw*%.5f:ih*%.5f", crw, crh, crx, cry)
		}
		export_concat_fit(fb, W, H, W, H)
		fmt.sbprintf(fb, ",fps=30")
		fmt.sbprintf(fb, ",setsar=1")
		strings.write_string(fb, export_still_loop(sg.dur))
		return
	}
	fmt.sbprintf(fb, "%strim=%.3f:%.3f,settb=AVTB,setpts=(PTS-STARTPTS)/%.5f", exp_vin(seg_inp[i]), t0, t1, sp)
	if sg.zoom_anim {
		export_emit_kenburns(fb, i, segW, segH, 0, 0, "yuv420p")
		export_concat_fit(fb, W, H, W, H)
		fmt.sbprintf(fb, ",setsar=1")
		return
	}
	if seg_cropped(i) {
		crx, cry, crw, crh := seg_crop(i)
		fmt.sbprintf(fb, ",crop=iw*%.5f:ih*%.5f:iw*%.5f:ih*%.5f", crw, crh, crx, cry)
	}
	export_concat_fit(fb, W, H, W, H)
	fmt.sbprintf(fb, ",fps=30")
	// setsar=1: o concat recusa pedaços do MESMO tamanho com SAR diferente.
	// JPEG/retrato traz SAR tipo 2877:2876; o scale de outra foto sai 1380960:1379761
	// — tamanho 1440x1918 nos dois, e o export morria ("Input link in0:v0 parameters
	// do not match"). Sem isto um slideshow de fotos quebra.
	fmt.sbprintf(fb, ",format=yuv420p,setsar=1")
}

// Arredonde limites absolutos. Arredondar cada duração separadamente
// acumula o erro a cada corte, enquanto adelay segue o relógio da timeline.
export_frame :: proc(t: f32) -> int {
	return int(math.round(f64(t)*30))
}

export_black_frames :: proc(fb: ^strings.Builder, W, H, frames, piece: int) {
	fmt.sbprintf(fb, "color=c=black:s=%dx%d:r=30,trim=end_frame=%d,format=yuv420p,setsar=1[p%d];", W, H, frames, piece)
}

export_emit_direct_video :: proc(fb: ^strings.Builder, idxs: []int, W, H: int, total: f32, seg_inp: []int) -> string {
	piece, cursor := 0, 0
	for idx in idxs {
		sg := segs[idx]
		first, end := export_frame(sg.start), export_frame(sg.start + sg.dur)
		if first > cursor {
			export_black_frames(fb, W, H, first - cursor, piece)
			piece += 1
		}
		export_emit_direct_clip(fb, idx, W, H, seg_inp)
		// O trim da fonte e a conversão de velocidade podem entregar um quadro
		// a menos ou a mais. Complete a cauda antes de limitar o trecho.
		fmt.sbprintf(fb, ",tpad=stop_mode=clone:stop=%d,trim=end_frame=%d[p%d];", end-first, end-first, piece)
		piece += 1
		cursor = end
	}
	if last := export_frame(total); last > cursor {
		export_black_frames(fb, W, H, last - cursor, piece)
		piece += 1
	}
	if piece == 1 do return "p0"
	for k in 0 ..< piece do fmt.sbprintf(fb, "[p%d]", k)
	fmt.sbprintf(fb, "concat=n=%d:v=1:a=0,settb=1/30,setpts=N[vcat];", piece)
	return "vcat"
}

// extrai 1 frame do vídeo em `t` (s) p/ PNG — usado quando o corte cai depois do fim
// do stream de vídeo (congela o último quadro e segue o áudio).
write_freeze_png :: proc(src: string, t: f32, out_png: string) -> bool {
	ss := max(t, 0)
	_, _, e := exec_capture([]string{
		"ffmpeg", "-y", "-nostdin", "-hide_banner", "-loglevel", "error",
		"-ss", fmt.tprintf("%.3f", ss), "-i", src,
		"-frames:v", "1", "-q:v", "2", out_png,
	})
	if e != nil do return false
	return os.exists(out_png) && !os.is_dir(out_png)
}

// gera os mapas de deslocamento (xmap/ymap) do efeito Distorção p/ o filtro `remap` do
// ffmpeg no export. Reproduz a MESMA matemática do BULGE_FS (WYSIWYG: export == preview).
// PGM P5 16-bit big-endian, w×h; o VALOR de cada pixel = coordenada da FONTE a amostrar.
// remap depois é nativo/rápido (o geq equivalente seria ~20x mais lento que tempo real).
write_bulge_maps :: proc(str, cx, cy, rad: f32, w, h: int, xpath, ypath: string) -> bool {
	if w < 2 || h < 2 do return false
	asp := f32(w) / f32(h)
	hdr := fmt.tprintf("P5\n%d %d\n65535\n", w, h)
	xb := make([dynamic]u8, 0, len(hdr) + w*h*2, context.temp_allocator)
	yb := make([dynamic]u8, 0, len(hdr) + w*h*2, context.temp_allocator)
	for b in transmute([]u8)hdr { append(&xb, b); append(&yb, b) }
	for yy in 0 ..< h {
		ly := f32(yy) / f32(h)
		dy := ly - cy
		for xx in 0 ..< w {
			lx := f32(xx) / f32(w)
			dx := lx - cx
			dist := math.sqrt((dx*asp)*(dx*asp) + dy*dy)
			f := f32(0)
			if dist < rad { t := 1 - dist/rad; f = str*t*t }
			ix := clamp(int((lx - dx*f)*f32(w) + 0.5), 0, w-1)
			iy := clamp(int((ly - dy*f)*f32(h) + 0.5), 0, h-1)
			append(&xb, u8(ix >> 8), u8(ix & 0xff)) // 16-bit big-endian (PGM)
			append(&yb, u8(iy >> 8), u8(iy & 0xff))
		}
	}
	return os.write_entire_file(xpath, xb[:]) == nil && os.write_entire_file(ypath, yb[:]) == nil
}

// trecho da FONTE que o segmento i consome: [t0,t1] mais o quanto falta congelar nas pontas
// quando não há footage p/ os handles do dissolver. FONTE ÚNICA DA VERDADE — o mesmo cálculo
// alimenta o `-ss` do input E o `trim` do filtro; se os dois divergissem, o vídeo exportado
// sairia deslocado/dessincronizado SEM erro nenhum. hd/tl = esticões da transição (0 fora dela).
seg_src_span :: proc(i: int, hd, tl: f32) -> (t0, t1, freeze_hd, freeze_tl: f32) {
	sg := segs[i]
	cc := &clips[sg.src]
	sp := sg.speed <= 0 ? f32(1) : sg.speed
	if cc.is_img do return 0, sg.dur + hd + tl, 0, 0 // imagem: input em loop, sempre do 0
	head_avail := sg.in_off                             // footage antes do in-point
	tail_avail := max(0, cc.dur - (sg.in_off + sg.dur*sp)) // footage depois do out-point
	real_hd := min(hd, head_avail); real_tl := min(tl, tail_avail)
	return sg.in_off - real_hd, sg.in_off + sg.dur*sp + real_tl, hd - real_hd, tl - real_tl
}

// CreateProcessW (que o os.process_start usa passando tudo em lpCommandLine) trunca a linha
// de comando em 32767 wchars. CMDLINE_MAX deixa margem para o quoting que o Odin aplica.
CMDLINE_MAX :: 30000
// comprimento aproximado da linha que o Windows vai montar: cada argumento entra entre
// aspas e separado por espaço, daí os 3 chars de sobrecarga por argumento.
cmdline_len :: proc(args: [dynamic]string) -> int {
	n := 0
	for a in args do n += len(a) + 3
	return n
}

// monta a LINHA DE COMANDO inteira do ffmpeg (inputs + filtergraph + codecs + saída)
// e devolve sem executar nada. Separada do start_export para poder ser TESTADA como texto:
// erro aqui não aborta coisa nenhuma — o ffmpeg aceita um grafo com o trim deslocado, sai
// com código 0 e entrega um arquivo válido com o áudio fora do lugar. Ver export_test.odin.
//
// dry=true: não toca disco nem GPU — pula o render dos PNGs de texto (que precisa de GL) e
// a escrita dos mapas do remap, seguindo como se os dois tivessem dado certo. O comando
// montado é o MESMO, então dá p/ conferir o grafo sem janela de raylib nem temporários.
//
// O grafo sai TAMBÉM como segundo retorno porque ele não viaja mais dentro de `args`: vai
// num arquivo, passado por -filter_complex_script (ver lá embaixo). Sem isso os testes não
// teriam como inspecionar o filtergraph.
export_build_args :: proc(out: string, gpu: bool, dry := false) -> (args: [dynamic]string, graph: string, ok: bool) {
	full_total := timeline_dur()
	if full_total <= 0 { set_toast("Nada na timeline para exportar"); return nil, "", false }
	range_start := export_range_on ? clamp(export_range_start, f32(0), full_total) : f32(0)
	range_end := export_range_on ? clamp(export_range_end, range_start, full_total) : full_total
	total := range_end - range_start
	if total <= 0.001 { set_toast("Intervalo vazio para exportar"); return nil, "", false }
	// MÍDIA AINDA IMPORTANDO: recusa em vez de exportar um buraco preto. A guarda mora aqui
	// (e não só no botão) porque este é o ponto por onde TODA exportação passa — e é o que os
	// testes exercitam. Rota real: abrir um .ovp e apertar Exportar antes do bin terminar.
	if imp := segs_importing(); imp > 0 {
		set_toast(rl.TextFormat("%d clipe(s) ainda importando — espere terminar", i32(imp)))
		return nil, "", false
	}
	W, H := export_dims()
	want_video := export_fmt != .MP3 // MP3 = só áudio: pula todo o ramo de vídeo do filtro
	for i in 0 ..< MAX_SEGS { exp_still[i] = false; exp_ainp[i] = -1 }
	exp_movies = make([dynamic]ExpMovie, context.temp_allocator)

	args = make([dynamic]string, context.temp_allocator)
	// -nostdin: app GUI não tem stdin útil; sem isto o ffmpeg às vezes fica à espera
	// de um 'q' no handle herdado e a exportação nunca acaba.
	// max_muxing_queue_size vai NAS SAÍDAS (não aqui): é opção de output; antes do
	// 1º -i o ffmpeg recusa com "cannot be applied to input url".
	// filter_threads 0 = 1 thread por núcleo no filtergraph (overlay/scale/eq). Sem isto o
	// ffmpeg fica quase single-thread no grafo composto — o encode NVENC espera o filtro.
	append(&args, "ffmpeg", "-y", "-nostdin", "-hide_banner", "-loglevel", "error",
		"-filter_threads", "0", "-filter_complex_threads", "0",
		"-progress", "pipe:2", "-nostats")

	// clipes de TEXTO: renderiza cada um num PNG RGBA do tamanho do canvas (já
	// posicionado/estilizado) p/ virar overlay. Feito ANTES de montar os inputs.
	if !dry {
		// os.remove junto: `delete` solta só a string. O bloco de conclusão do export apaga
		// os arquivos, mas quando a tentativa anterior morreu antes dele (ffmpeg fora do PATH,
		// comando recusado) os temporários ficavam no %TEMP% até o sweep do próximo lançamento.
		for f in export_tmp_files { os.remove(f); delete(f) }
		clear(&export_tmp_files)
	}
	text_png: [MAX_SEGS]string
	CapOv :: struct { inp: int, t0, t1: f32, png: string }
	cap_ovs: [MAX_SEGS][dynamic]CapOv
	for i in 0 ..< MAX_SEGS do cap_ovs[i] = make([dynamic]CapOv, context.temp_allocator)
	for i in 0 ..< nsegs {
		if !want_video do break // MP3: sem overlay de texto
		if !seg_ready(i) do continue
		c := &clips[segs[i].src]
		if !c.is_text do continue
		if c.is_caps do continue // legendas: um PNG por fala, montado com os inputs
		p := fmt.tprintf("%s_%d_%d_txt%d.png", AUDIO_BASE, u32(win.GetCurrentProcessId()), c.aid, i)
		if dry || render_text_png(c, key_text_base(segs[i]), p) { // dry: sem GL, finge que o PNG saiu
			text_png[i] = p
			if !dry do append(&export_tmp_files, strings.clone(p))
		}
	}

	// transições CENTRADAS: cada B com d=trans estica a cabeça `d/2` (thead) e o clipe de
	// saída A estica a cauda `d/2` (ttail); os dois fazem crossfade sobre `d` s no corte.
	// Dissolve orgânico: A e B esticam a janela, mas o mix (opacidade + fumaça) vai no
	// geq — sem fade=t=in/out do dissolver limpo. ghost_out_* marca o clipe que SAI.
	thead: [MAX_SEGS]f32; ttail: [MAX_SEGS]f32; tfin: [MAX_SEGS]f32; tfout: [MAX_SEGS]f32
	ghost_out_d: [MAX_SEGS]f32; ghost_out_t0: [MAX_SEGS]f32; ghost_out_mode: [MAX_SEGS]int
	slide_in_dx, slide_in_dy, slide_in_t0, slide_in_d: [MAX_SEGS]f32
	slide_out_dx, slide_out_dy, slide_out_t0, slide_out_d: [MAX_SEGS]f32
	zoom_t0, zoom_d: [MAX_SEGS]f32
	zoom_out_t0, zoom_out_d: [MAX_SEGS]f32
	zoom_out_grow: [MAX_SEGS]bool // true = A cresce; false = B encolhe de 1.85
	flash_t0, flash_d: [MAX_SEGS]f32
	flash_in, flash_out: [MAX_SEGS]bool
	spin_t0, spin_d, spin_sign: [MAX_SEGS]f32 // sign +1 sai, -1 entra
	flip_t0, flip_d: [MAX_SEGS]f32
	flip_out: [MAX_SEGS]bool // true = A (1ª metade)
	glitch_t0, glitch_d: [MAX_SEGS]f32
	shake_t0, shake_d: [MAX_SEGS]f32
	shake_in, shake_out: [MAX_SEGS]bool
	// transições de EDIT: papel de B (entra) e de A (sai) — um clipe pode ter os dois
	edit_in_mode, edit_out_mode: [MAX_SEGS]int
	edit_in_t0, edit_in_d, edit_out_t0, edit_out_d: [MAX_SEGS]f32
	for i in 0 ..< nsegs {
		d := seg_trans(i)
		if d > 0 {
			thead[i] = max(thead[i], d/2)
			a := trans_prev(i)
			if a >= 0 do ttail[a] = max(ttail[a], d/2)
			mode := segs[i].trans_mode
			t0 := segs[i].start - d/2
			switch {
			case trans_is_dissolve(mode):
				tfin[i] = max(tfin[i], d)
				if a >= 0 do tfout[a] = max(tfout[a], d)
			case trans_is_mask(mode):
				if a >= 0 {
					ghost_out_d[a] = max(ghost_out_d[a], d)
					ghost_out_t0[a] = t0
					ghost_out_mode[a] = mode
				}
			case trans_is_slide(mode):
				dx, dy := trans_slide_dir(mode)
				slide_in_dx[i] = -dx; slide_in_dy[i] = -dy
				slide_in_t0[i] = t0; slide_in_d[i] = d
				if a >= 0 {
					slide_out_dx[a] = dx; slide_out_dy[a] = dy
					slide_out_t0[a] = t0; slide_out_d[a] = d
				}
			case mode == TRANS_ZOOM:
				zoom_t0[i] = t0; zoom_d[i] = d
			case mode == TRANS_ZOOM_OUT:
				zoom_out_t0[i] = t0; zoom_out_d[i] = d; zoom_out_grow[i] = false
				if a >= 0 { zoom_out_t0[a] = t0; zoom_out_d[a] = d; zoom_out_grow[a] = true }
			case mode == TRANS_FLASH:
				flash_t0[i] = t0; flash_d[i] = d; flash_in[i] = true
				if a >= 0 { flash_t0[a] = t0; flash_d[a] = d; flash_out[a] = true }
			case mode == TRANS_SPIN:
				spin_t0[i] = t0; spin_d[i] = d; spin_sign[i] = -1
				if a >= 0 { spin_t0[a] = t0; spin_d[a] = d; spin_sign[a] = 1 }
			case mode == TRANS_FLIP:
				flip_t0[i] = t0; flip_d[i] = d; flip_out[i] = false
				if a >= 0 { flip_t0[a] = t0; flip_d[a] = d; flip_out[a] = true }
			case mode == TRANS_GLITCH:
				glitch_t0[i] = t0; glitch_d[i] = d
				tfin[i] = max(tfin[i], d)
				if a >= 0 { glitch_t0[a] = t0; glitch_d[a] = d; tfout[a] = max(tfout[a], d) }
			case mode == TRANS_SHAKE:
				shake_t0[i] = t0; shake_d[i] = d; shake_in[i] = true
				if a >= 0 { shake_t0[a] = t0; shake_d[a] = d; shake_out[a] = true }
			case trans_is_edit(mode):
				edit_in_mode[i] = mode; edit_in_t0[i] = t0; edit_in_d[i] = d
				if a >= 0 { edit_out_mode[a] = mode; edit_out_t0[a] = t0; edit_out_d[a] = d }
				if mode == TRANS_BLUR { // desfoque cruza as opacidades como o dissolver
					tfin[i] = max(tfin[i], d)
					if a >= 0 do tfout[a] = max(tfout[a], d)
				}
			}
		}
	}

	cutout_inp: [MAX_SEGS]int
    for &v in cutout_inp do v = -1
    seg_inp: [MAX_SEGS]int
	bulge_xin: [MAX_SEGS]int // input do xmap do bulge (-1 = sem efeito); ymap = bulge_yin
	bulge_yin: [MAX_SEGS]int
	bulge_anim: [MAX_SEGS]bool // wobble: mapas são sequência em loop (não 1 frame estático)
	fx_xin: [MAX_FX]int; fx_yin: [MAX_FX]int // mapas de remap dos clipes de efeito de DISTORÇÃO
	for i in 0 ..< MAX_SEGS { seg_inp[i] = -1; bulge_xin[i] = -1; bulge_yin[i] = -1 }
	for k in 0 ..< MAX_FX { fx_xin[k] = -1; fx_yin[k] = -1 }
	inp := 0
	for i in 0 ..< nsegs {
		if !seg_ready(i) do continue
		c := &clips[segs[i].src]
		if !want_video && !c.src_audio do continue // MP3: só fontes com áudio viram input
		// CLIPE SEPARADO / INTERVALO: segmento que não toca o trecho (com os esticões da
		// transição) nem entra no comando. Sem input ele sai do vídeo e do mix sozinho
		// (seg_inp = -1); o buraco vira preto/silêncio fora do trecho recortado.
		if export_range_on {
			s0 := segs[i].start - thead[i]
			s1 := segs[i].start + segs[i].dur + ttail[i]
			if s1 <= range_start + 0.001 || s0 >= range_end - 0.001 do continue
		}
		if c.is_text && c.is_caps && len(c.caps) > 0 {
			// uma entrada por fala visível neste segmento (PNG WYSIWYG + enable)
			sgc := segs[i]
			spd := sgc.speed <= 0 ? f32(1) : sgc.speed
			src0 := sgc.in_off
			src1 := sgc.in_off + sgc.dur * spd
			for qi in 0 ..< len(c.caps) {
				q := c.caps[qi]
				if q.t1 <= src0 + 0.01 || q.t0 >= src1 - 0.01 do continue
				t0 := sgc.start + (max(q.t0, src0) - src0) / spd
				t1 := sgc.start + (min(q.t1, src1) - src0) / spd
				if t1 - t0 < 0.04 do continue
				p := fmt.tprintf("%s_%d_%d_cap%d_%d.png", AUDIO_BASE, u32(win.GetCurrentProcessId()), c.aid, i, qi)
				tmp := c^
				tmp.is_caps = false
				tmp.text = q.text
				if dry || render_text_png(&tmp, key_text_base(sgc), p) {
					append(&args, "-loop", "1", "-framerate", "30", "-t", fmt.tprintf("%.3f", t1 - t0))
					append(&args, "-i", p)
					append(&cap_ovs[i], CapOv{ inp, t0, t1, p })
					inp += 1
					if !dry do append(&export_tmp_files, strings.clone(p))
				}
			}
			continue
		}
		if c.is_text { // overlay de texto = PNG estático (como imagem); pula se o render falhou
			if text_png[i] == "" do continue
			append(&args, "-loop", "1", "-framerate", "30", "-t", fmt.tprintf("%.3f", segs[i].dur + thead[i] + ttail[i]))
			append(&args, "-i", text_png[i])
			seg_inp[i] = inp; inp += 1
			continue
		}
		if c.is_img {
			// 1 frame @ 30fps. A duração vai no filtro `loop` DEPOIS do scale — ver export_still_loop.
			append(&args, "-framerate", "30")
			append(&args, "-i", c.path)
			seg_inp[i] = inp; inp += 1
		} else if want_video && !c.is_audio && !segs[i].aonly {
			// ZONA SÓ-ÁUDIO (live com áudio > vídeo): o corte começa depois do último
			// frame. Em vez de falhar com MP4 de 0 bytes, congela o último quadro num PNG
			// e usa como still; o áudio vem num 2º input do arquivo original.
			SEEK_PAD :: f32(2)
			t0, _, _, _ := seg_src_span(i, thead[i], ttail[i])
			vend := clip_video_end(c)
			if vend > 0 && t0 >= vend - 0.05 {
				ft := max(vend - 0.15, 0)
				fp := fmt.tprintf("%s_%d_%d_freeze%d.png", AUDIO_BASE, u32(win.GetCurrentProcessId()), c.aid, i)
				// testes dry usam path falso ("A.mp4"): só monta o comando. dump-export
				// e o botão real têm arquivo no disco — grava o PNG mesmo em dry p/ o
				// ffmpeg do dump achar o frame.
				if os.exists(c.path) {
					if !write_freeze_png(c.path, ft, fp) {
						set_toast("Falha ao capturar frame para a parte sem vídeo")
						return nil, "", false
					}
					append(&export_tmp_files, strings.clone(fp))
				}
				append(&args, "-framerate", "30", "-i", fp)
				seg_inp[i] = inp; inp += 1
				exp_still[i] = true
				if c.src_audio {
					exp_ainp[i] = exp_add_movie(c, segs[i].in_off - SEEK_PAD)
				}
			} else {
				// SEEK NA FONTE (movie=…:seek_point): pula pro keyframe e decodifica só até o
				// ponto pedido. Só com o trim, o ffmpeg DECODIFICA O ARQUIVO DESDE O ZERO até o
				// in-point — num trecho aos 60min de uma live de 4h a exportação levava minutos só
				// p/ COMEÇAR (medido: >120s, contra 0.7s com seek). O movie preserva os timestamps
				// originais, então todo `trim`/`atrim` do grafo (tempo ABSOLUTO da fonte) fica
				// intacto. Recua um keyframe (SEEK_PAD) do trecho pedido: garante que o trim tenha
				// material antes do in-point mesmo se o keyframe cair depois dele.
				// Por que movie e não `-ss -copyts -i`: ver MOVIE_BASE.
				sp := segs[i].speed <= 0 ? f32(1) : segs[i].speed
				mfps := sp < 1 ? clamp(int(math.ceil(30 / sp)), 30, 120) : 30
				seg_inp[i] = exp_add_movie(c, t0 - SEEK_PAD, mfps)
			}
		} else {
			// áudio puro / MP3 / aonly: só o arquivo-fonte
			SEEK_PAD :: f32(2)
			t0, _, _, _ := seg_src_span(i, thead[i], ttail[i])
			seg_inp[i] = exp_add_movie(c, t0 - SEEK_PAD)
		}
		// EFEITO Distorção: mapas xmap/ymap viram inputs p/ o remap (tamanho segW×segH).
		// Estático = 1 par (remap repete o frame). Wobble = 1 PERÍODO de mapas em sequência,
		// consumidos em loop (stream_loop) sincronizados ao vídeo em fps=30.
        if want_video && cutout_valid(segs[i].cutout) && !c.is_audio && !segs[i].aonly {
            co:=segs[i].cutout
            if !dry && !os.exists(cutout_path(co)) {
                set_toast("Cache do recorte IA ausente. Refaca o recorte antes de exportar."); return nil,"",false
            }
            if segs[i].zoom_anim || bulge_active(segs[i]) {
                set_toast("Recorte IA: desative Pan & Zoom/distorcao antes de exportar"); return nil,"",false
            }
            append(&args,"-f","rawvideo","-pixel_format","gray","-video_size",fmt.tprintf("%dx%d",co.w,co.h),"-framerate","15","-i",cutout_path(co))
            cutout_inp[i]=inp; inp+=1
        }
		if want_video && !c.is_audio && !segs[i].aonly && bulge_active(segs[i]) {
			sg := segs[i]
			segW, segH := seg_export_dims(i, W, H)
			cx := clamp(0.5 + sg.bulge_x, 0, 1); cy := clamp(0.5 + sg.bulge_y, 0, 1)
			rad := sg.bulge_r <= 0 ? BULGE_R_DEF : sg.bulge_r
			pid := u32(win.GetCurrentProcessId())
			if abs(sg.wobble) < 0.001 { // ESTÁTICO: 1 par de mapas
				xp := fmt.tprintf("%s_%d_%d_bx%d.pgm", AUDIO_BASE, pid, c.aid, i)
				yp := fmt.tprintf("%s_%d_%d_by%d.pgm", AUDIO_BASE, pid, c.aid, i)
				if dry || write_bulge_maps(sg.bulge, cx, cy, rad, segW, segH, xp, yp) {
					append(&args, "-i", xp); bulge_xin[i] = inp; inp += 1
					append(&args, "-i", yp); bulge_yin[i] = inp; inp += 1
					if !dry { append(&export_tmp_files, strings.clone(xp)); append(&export_tmp_files, strings.clone(yp)) }
				}
			} else { // WOBBLE: N pares (1 período) numerados _%03d.pgm
				hz := sg.wobble_speed <= 0 ? WOBBLE_HZ_DEF : sg.wobble_speed
				N := clamp(int(30/hz + 0.5), 2, 90) // frames por período (@30fps), limitado
				okall := true
				for k in 0 ..< N {
					s := bulge_at(sg, f32(k)/30)
					xk := fmt.tprintf("%s_%d_%d_bx%d_%03d.pgm", AUDIO_BASE, pid, c.aid, i, k)
					yk := fmt.tprintf("%s_%d_%d_by%d_%03d.pgm", AUDIO_BASE, pid, c.aid, i, k)
					if !(dry || write_bulge_maps(s, cx, cy, rad, segW, segH, xk, yk)) { okall = false; break }
					if !dry { append(&export_tmp_files, strings.clone(xk)); append(&export_tmp_files, strings.clone(yk)) }
				}
				if okall {
					segsec := sg.dur + thead[i] + ttail[i] + 0.3
					loops := int(segsec*30)/N + 2 // repetições p/ cobrir todo o segmento (+ folga)
					xpat := fmt.tprintf("%s_%d_%d_bx%d_%%03d.pgm", AUDIO_BASE, pid, c.aid, i)
					ypat := fmt.tprintf("%s_%d_%d_by%d_%%03d.pgm", AUDIO_BASE, pid, c.aid, i)
					ls := fmt.tprintf("%d", loops)
					append(&args, "-stream_loop", ls, "-framerate", "30", "-i", xpat); bulge_xin[i] = inp; inp += 1
					append(&args, "-stream_loop", ls, "-framerate", "30", "-i", ypat); bulge_yin[i] = inp; inp += 1
					bulge_anim[i] = true
				}
			}
		}
	}
	// mapas de remap dos clipes de efeito de DISTORÇÃO (tamanho do QUADRO W×H; write_bulge_maps
	// reproduz o BULGE_FS -> export == preview). Estático (wobble no export = intensidade base).
	for k in 0 ..< nfx {
		if !want_video do break // MP3: sem efeitos de vídeo
		e := fxsegs[k]
		if e.kind != FX_DISTORT do continue
		cx := clamp(0.5+e.cx, 0, 1); cy := clamp(0.5+e.cy, 0, 1)
		rad := e.radius <= 0 ? BULGE_R_DEF : e.radius
		pid := u32(win.GetCurrentProcessId())
		xp := fmt.tprintf("%s_%d_fxbx%d.pgm", AUDIO_BASE, pid, k)
		yp := fmt.tprintf("%s_%d_fxby%d.pgm", AUDIO_BASE, pid, k)
		if dry || write_bulge_maps(e.amount, cx, cy, rad, W, H, xp, yp) {
			append(&args, "-i", xp); fx_xin[k] = inp; inp += 1
			append(&args, "-i", yp); fx_yin[k] = inp; inp += 1
			if !dry { append(&export_tmp_files, strings.clone(xp)); append(&export_tmp_files, strings.clone(yp)) }
		}
	}
	if inp == 0 && len(exp_movies) == 0 { set_toast("Nada para exportar"); return nil, "", false }

	fb := strings.builder_make(context.temp_allocator)
	if want_video {
	dir_idxs: [MAX_SEGS]int
	ndir, dir_ok := export_direct_plan(&dir_idxs, seg_inp[:])
	vlabel: string
	vc := 0
	if dir_ok {
		vlabel = export_emit_direct_video(&fb, dir_idxs[:ndir], W, H, full_total, seg_inp[:])
	} else {
	fmt.sbprintf(&fb, "color=c=black:s=%dx%d:r=30:d=%.3f[b0];", W, H, full_total)
	vlabel = "b0"
	for t in 0 ..< g_nv {
		if track_hidden[t] do continue // trilha oculta (olho): fora do vídeo exportado (áudio segue mixado)
		for i in 0 ..< nsegs {
			if segs[i].track != t || clips[segs[i].src].is_audio || segs[i].aonly do continue
			if seg_inp[i] < 0 && !(clips[segs[i].src].is_caps && len(cap_ovs[i]) > 0) do continue
			sg := segs[i]
			cc := &clips[sg.src]
			hd := thead[i]; tl := ttail[i]                        // esticões da transição (cabeça/cauda)
			fin := tfin[i]; fout := tfout[i] // dissolver; o fade PRETO (vfin/vfout) vai à parte —
			                                 // são rampas independentes, com origens diferentes
			start2 := sg.start - hd              // começa `hd` s antes (metade do dissolver de entrada)
			tend := sg.start + sg.dur + tl       // termina `tl` s depois (metade do dissolver de saída)
			if cc.is_caps && len(cap_ovs[i]) > 0 {
				for ov in cap_ovs[i] {
					fmt.sbprintf(&fb, "[%d:v]trim=0:%.3f,setpts=PTS-STARTPTS+%.3f/TB,scale=%d:%d,format=rgba",
						ov.inp, ov.t1 - ov.t0, ov.t0, W, H)
                    key_filters(&fb,sg)
					export_trans_fades(&fb, ov.t0, ov.t1, 0, 0, sg.start, sg.start+sg.dur, sg.vfin, sg.vfout)
					fmt.sbprintf(&fb, "[v%d];", vc)
					nb := fmt.tprintf("c%d", vc)
                    ox,oy := key_text_xy(sg,"(main_w-overlay_w)/2","(main_h-overlay_h)/2")
                    fmt.sbprintf(&fb, "[%s][v%d]overlay=x='%s':y='%s':enable='between(t\\,%.3f\\,%.3f)':eof_action=pass[%s];",
						vlabel, vc, ox, oy, ov.t0, ov.t1, nb)
					vlabel = nb; vc += 1
				}
				continue
			}
			if cc.is_text { // PNG full-canvas já posicionado: overlay em 0:0}
				fmt.sbprintf(&fb, "[%d:v]trim=0:%.3f,setpts=PTS-STARTPTS+%.3f/TB,scale=%d:%d,format=rgba",
					seg_inp[i], sg.dur+hd+tl, start2, W, H)
                key_filters(&fb,sg)
				export_trans_fades(&fb, start2, tend, fin, fout, sg.start, sg.start+sg.dur, sg.vfin, sg.vfout)
				if flash_out[i] do fmt.sbprintf(&fb, ",fade=t=out:st=%.3f:d=%.3f:c=white", flash_t0[i], flash_d[i]/2)
				if flash_in[i]  do fmt.sbprintf(&fb, ",fade=t=in:st=%.3f:d=%.3f:c=white", flash_t0[i]+flash_d[i]/2, flash_d[i]/2)
				if shake_out[i] do fmt.sbprintf(&fb, ",fade=t=out:st=%.3f:d=%.3f:alpha=1", shake_t0[i]+shake_d[i]*0.5, max(shake_d[i]*0.08, 0.02))
				if shake_in[i]  do fmt.sbprintf(&fb, ",fade=t=in:st=%.3f:d=%.3f:alpha=1", shake_t0[i]+shake_d[i]*0.5, max(shake_d[i]*0.08, 0.02))
				gmask := 0
				if trans_is_mask(sg.trans_mode) {
					if td := seg_trans(i); td > 0.01 do export_emit_cut_mask(&fb, start2, td, false, false, vc*2+gmask, W, H, sg.trans_mode)
					else do export_emit_cut_mask(&fb, start2, 1, true, false, vc*2+gmask, W, H, sg.trans_mode)
					gmask += 1
				}
				if ghost_out_d[i] > 0.01 do export_emit_cut_mask(&fb, ghost_out_t0[i], ghost_out_d[i], false, true, vc*2+gmask, W, H, ghost_out_mode[i])
				if zoom_d[i] > 0.01 {
					fmt.sbprintf(&fb, ",scale=w='max(2\\,trunc(iw*(0.22+0.78*min(1\\,max(0\\,(t-%.3f)/%.3f))))/2)*2':h='max(2\\,trunc(ih*(0.22+0.78*min(1\\,max(0\\,(t-%.3f)/%.3f))))/2)*2':eval=frame",
						zoom_t0[i], zoom_d[i], zoom_t0[i], zoom_d[i])
				}
				export_emit_zoom_out(&fb, zoom_out_t0[i], zoom_out_d[i], zoom_out_grow[i])
				export_emit_spin(&fb, spin_t0[i], spin_d[i], spin_sign[i])
				export_emit_flip(&fb, flip_t0[i], flip_d[i], flip_out[i])
				export_emit_glitch(&fb, glitch_t0[i], glitch_d[i])
				// texto: a prévia só escala (sem shader nem esticão), então aqui também
				export_emit_edit_scale(&fb, edit_in_mode[i], edit_in_t0[i], edit_in_d[i], true, false)
				export_emit_edit_scale(&fb, edit_out_mode[i], edit_out_t0[i], edit_out_d[i], false, false)
				fmt.sbprintf(&fb, "[v%d];", vc)
				nb := fmt.tprintf("c%d", vc)
				ox, oy := export_overlay_xy(0, 0, slide_in_dx[i], slide_in_dy[i], slide_in_t0[i], slide_in_d[i], slide_out_dx[i], slide_out_dy[i], slide_out_t0[i], slide_out_d[i])
				ox, oy = motion_seg_export(sg, ox, oy)
                ox,oy = key_text_xy(sg,ox,oy)
				ox, oy = export_shake_xy(ox, oy, shake_t0[i], shake_d[i])
				en := export_overlay_enable(start2, tend, edit_in_mode[i], edit_in_t0[i], edit_in_d[i], edit_out_mode[i], edit_out_t0[i], edit_out_d[i])
				fmt.sbprintf(&fb, "[%s][v%d]overlay=x='%s':y='%s':enable='%s':eof_action=pass[%s];",
					vlabel, vc, ox, oy, en, nb)
				vlabel = nb; vc += 1
				continue
			}
			// RECORTE: a região recortada (aspecto crw:crh no modelo 16:9) é ajustada ao canvas
			// como no preview. Sem recorte (1,1) reduz ao box 16:9 de antes.
			crx, cry, crw, crh := seg_crop(i)
			segW, segH := seg_export_dims(i, W, H)
			op := sg.opacity
			sp := sg.speed <= 0 ? 1 : sg.speed
			// rgba só quando o overlay PRECISA de alpha (opacidade, giro, fade, dissolver,
			// chroma key). No recorte simples o yuv420p evita 4 bytes/pixel + conversão no
			// overlay — o caminho mais comum (cortar e exportar) saía ~1.5–2× mais lento à toa.
			_, has_ck := export_chroma_for_seg(i)
			need_a := sg.anim.curves[3].n+sg.anim.curves[4].n>0 || op < 0.999 || abs(sg.rot) > 0.5 || fin > 0.01 || fout > 0.01 || sg.vfin > 0.01 || sg.vfout > 0.01 || trans_is_mask(sg.trans_mode) || ghost_out_d[i] > 0.01 || spin_d[i] > 0.01 || flip_d[i] > 0.01 || glitch_d[i] > 0.01 || has_ck || sg.mask.kind > 0 || cutout_inp[i]>=0
			pix := need_a ? "rgba" : "yuv420p"
			// vídeo consome (in_off-hd)..(in_off+dur*sp+tl) — hd=pré-roll, tl=pós-roll do
			// dissolver; imagem usa o input em loop. setpts posiciona em start2.
			// FOLGA insuficiente: se a fonte não tem footage p/ o pré/pós-roll, apara só o
			// que existe e CONGELA o resto com tpad (clone do 1º/último frame) — o dissolver
			// funciona entre quaisquer clipes sem o usuário aparar nada. (hd/tl só são >0 em
			// transições, onde sp==1, então a matemática de folga usa dur diretamente.)
			t0, t1, freeze_hd, freeze_tl := seg_src_span(i, hd, tl)
			still := cc.is_img || exp_still[i]
			if still { // PNG / frame congelado: input de 1 frame, trim em tempo local 0..dur
				t0 = 0
				t1 = sg.dur + hd + tl
				freeze_hd, freeze_tl = 0, 0
			}
			// trim em tempo ABSOLUTO da fonte: o input pode vir seekado (-ss), mas o -copyts
			// preserva os timestamps, então esta conta independe do seek (ver montagem dos inputs)
			if still {
				if sg.zoom_anim {
					fmt.sbprintf(&fb, "%s%s,loop=-1:size=1:start=0,trim=%.3f:%.3f,setpts=PTS-STARTPTS",
						exp_vin(seg_inp[i]), export_still_supersample(int(cc.vw), int(cc.vh)), t0, t1)
				} else {
					fmt.sbprintf(&fb, "%sloop=-1:size=1:start=0,trim=%.3f:%.3f,setpts=PTS-STARTPTS", exp_vin(seg_inp[i]), t0, t1)
				}
			} else {
				fmt.sbprintf(&fb, "%strim=%.3f:%.3f", exp_vin(seg_inp[i]), t0, t1)
				if freeze_hd > 0.001 do fmt.sbprintf(&fb, ",tpad=start_mode=clone:start_duration=%.3f", freeze_hd)
				if freeze_tl > 0.001 do fmt.sbprintf(&fb, ",tpad=stop_mode=clone:stop_duration=%.3f", freeze_tl)
			}
			// SEM pillarbox: a fonte de entrada JÁ está no seu aspecto real (nativo, auto-rotacionada
			// pelo ffmpeg). crop/scale/zoompan/bulge operam em frações de iw/ih do conteúdo (não de um
			// quadro 16:9), igual ao preview (WYSIWYG). seg_export_dims dá o box no aspecto da fonte, então
			// o scale final não estica. Vale p/ vídeo E imagem; texto (full-canvas) sai antes por outro caminho.
			// EFEITO Distorção: o remap precisa que o vídeo comece em PTS 0 (casa com os
			// mapas, estáticos ou em loop). Então reseta o PTS (só velocidade) ANTES do
			// remap e REPOSICIONA em start2 DEPOIS. Sem bulge, o setpts já posiciona direto.
			anim := sg.zoom_anim
			// zoom animado e bulge rodam em PTS 0 (o filtro casa com o tempo LOCAL) e a
			// reposição em start2 vem DEPOIS. Sem eles, o setpts já posiciona direto.
			if bulge_xin[i] >= 0 || anim {
				fmt.sbprintf(&fb, ",setpts=(PTS-STARTPTS)/%.5f", sp)
			} else {
				fmt.sbprintf(&fb, ",setpts=(PTS-STARTPTS)/%.5f+%.3f/TB", sp, start2)
			}
			if anim {
				export_emit_kenburns(&fb, i, segW, segH, hd, start2, pix)
			} else {
				// RECORTE estático: mantém só a sub-região (frações da fonte) antes de escalar
				if seg_cropped(i) do fmt.sbprintf(&fb, ",crop=iw*%.5f:ih*%.5f:iw*%.5f:ih*%.5f", crw, crh, crx, cry)
				strings.write_string(&fb, export_scale_clause(segW, segH, int(cc.vw), int(cc.vh), seg_cropped(i)))
				// distorce via remap ANTES da rotação; reposiciona em start2 após.
				if bulge_xin[i] >= 0 {
					fmt.sbprintf(&fb, ",fps=30,format=rgb24[bpre%d];[bpre%d][%d:v][%d:v]remap[brm%d];[brm%d]setpts=PTS+%.3f/TB,format=%s",
						vc, vc, bulge_xin[i], bulge_yin[i], vc, vc, start2, pix)
				} else {
					fmt.sbprintf(&fb, ",format=%s", pix)
				}
			}
			// EFEITOS de cor ANTES da rotação: eq/hue convertem p/ YUV (sem alpha); aplicar
			// depois do rotate=c=none perderia a transparência dos cantos rodados. Aqui o
			// vídeo ainda é opaco, então a conversão não custa nada; o rotate recria o alpha.
			export_color_filters(&fb, sg) // eq/hue/negate/vignette
            if cutout_inp[i]>=0 do cutout_export(&fb,sg.cutout,cutout_inp[i],vc,sg,hd,tl,start2,segW,segH,crx,cry,crw,crh)
			// CHROMA KEY no segmento (antes do rotate/overlay): o fundo da trilha de baixo
			// aparece pelos pixels transparentes. Não pode ir no composto da faixa.
			if ck, ok := export_chroma_for_seg(i); ok {
				fmt.sbprintf(&fb, ",format=rgba")
				export_emit_chroma(&fb, ck)
			}
			// transição de EDIT (desfoque/pixel/negativo): no quadro segW×segH, antes da
			// rotação — a prévia faz o mesmo no shader, nas coords locais da região
			export_emit_edit_px(&fb, edit_in_mode[i], edit_in_t0[i], edit_in_d[i], true, segW, segH)
			export_emit_edit_px(&fb, edit_out_mode[i], edit_out_t0[i], edit_out_d[i], false, segW, segH)
			export_emit_clip_mask(&fb, sg.mask, vc)
			if sg.anim.curves[3].n==0 && abs(sg.rot) > 0.5 {
				rad := sg.rot * math.PI/180
				fmt.sbprintf(&fb, ",rotate=%.5f:c=none:ow=rotw(%.5f):oh=roth(%.5f)", rad, rad, rad)
			}
			key_filters(&fb,sg)
            if sg.anim.curves[4].n==0 && op < 0.999 do fmt.sbprintf(&fb, ",colorchannelmixer=aa=%.3f", op)
			export_trans_fades(&fb, start2, tend, fin, fout, sg.start, sg.start+sg.dur, sg.vfin, sg.vfout)
			if flash_out[i] do fmt.sbprintf(&fb, ",fade=t=out:st=%.3f:d=%.3f:c=white", flash_t0[i], flash_d[i]/2)
			if flash_in[i]  do fmt.sbprintf(&fb, ",fade=t=in:st=%.3f:d=%.3f:c=white", flash_t0[i]+flash_d[i]/2, flash_d[i]/2)
			if shake_out[i] do fmt.sbprintf(&fb, ",fade=t=out:st=%.3f:d=%.3f:alpha=1", shake_t0[i]+shake_d[i]*0.5, max(shake_d[i]*0.08, 0.02))
			if shake_in[i]  do fmt.sbprintf(&fb, ",fade=t=in:st=%.3f:d=%.3f:alpha=1", shake_t0[i]+shake_d[i]*0.5, max(shake_d[i]*0.08, 0.02))
			gmask := 0
			if trans_is_mask(sg.trans_mode) {
				if td := seg_trans(i); td > 0.01 do export_emit_cut_mask(&fb, start2, td, false, false, vc*2+gmask, segW, segH, sg.trans_mode)
				else do export_emit_cut_mask(&fb, start2, 1, true, false, vc*2+gmask, segW, segH, sg.trans_mode)
				gmask += 1
			}
			if ghost_out_d[i] > 0.01 do export_emit_cut_mask(&fb, ghost_out_t0[i], ghost_out_d[i], false, true, vc*2+gmask, segW, segH, ghost_out_mode[i])
			if zoom_d[i] > 0.01 {
				fmt.sbprintf(&fb, ",scale=w='max(2\\,trunc(iw*(0.22+0.78*min(1\\,max(0\\,(t-%.3f)/%.3f))))/2)*2':h='max(2\\,trunc(ih*(0.22+0.78*min(1\\,max(0\\,(t-%.3f)/%.3f))))/2)*2':eval=frame",
					zoom_t0[i], zoom_d[i], zoom_t0[i], zoom_d[i])
			}
			export_emit_zoom_out(&fb, zoom_out_t0[i], zoom_out_d[i], zoom_out_grow[i])
			export_emit_spin(&fb, spin_t0[i], spin_d[i], spin_sign[i])
			export_emit_flip(&fb, flip_t0[i], flip_d[i], flip_out[i])
			export_emit_glitch(&fb, glitch_t0[i], glitch_d[i])
			export_emit_edit_scale(&fb, edit_in_mode[i], edit_in_t0[i], edit_in_d[i], true, true)
			export_emit_edit_scale(&fb, edit_out_mode[i], edit_out_t0[i], edit_out_d[i], false, true)
			if canvas_blur && canvas_base_seg(i) {
				// Branch the timed clip: cover the canvas, blur, then keep the original above.
				fmt.sbprintf(&fb, ",split[cbfg%d][cbsrc%d];[cbsrc%d]scale=%d:%d:force_original_aspect_ratio=increase,crop=%d:%d,setsar=1,gblur=sigma=%.3f:steps=3[cbblur%d];", vc, vc, vc, W, H, W, H, canvas_blur_sigma()*f32(min(W,H)), vc)
				fmt.sbprintf(&fb, "[%s][cbblur%d]overlay=0:0:enable='gte(t\\,%.3f)*lt(t\\,%.3f)':eof_action=repeat[cbbase%d];[cbfg%d]null", vlabel, vc, start2, tend, vc, vc)
				vlabel = fmt.tprintf("cbbase%d", vc)
			}
			fmt.sbprintf(&fb, "[v%d];", vc)
			nb := fmt.tprintf("c%d", vc)
			ox, oy := export_overlay_xy(sg.px, sg.py, slide_in_dx[i], slide_in_dy[i], slide_in_t0[i], slide_in_d[i], slide_out_dx[i], slide_out_dy[i], slide_out_t0[i], slide_out_d[i])
			ox, oy = motion_seg_export(sg, ox, oy)
            ox,oy = key_xy(sg,ox,oy)
			ox, oy = export_shake_xy(ox, oy, shake_t0[i], shake_d[i])
			en := export_overlay_enable(start2, tend, edit_in_mode[i], edit_in_t0[i], edit_in_d[i], edit_out_mode[i], edit_out_t0[i], edit_out_d[i])
			fmt.sbprintf(&fb, "[%s][v%d]overlay=x='%s':y='%s':enable='%s':eof_action=repeat[%s];",
				vlabel, vc, ox, oy, en, nb)
			vlabel = nb; vc += 1
		}
		// EFEITOS DE FAIXA ancorados NESTA trilha t: aplicam ao COMPOSTO até aqui (trilhas 0..t =
		// "o que está embaixo" do efeito), ANTES de compor as trilhas acima. Via split+overlay+
		// enable (limita também a saída dos filtros sem enable). Distorção = remap/lenscorrection; RGB = rgbashift;
		// os outros tipos = filtros baratos (scale/boxblur/noise/unsharp/vignette/lutrgb — sem geq RGB).
		for k in 0 ..< nfx {
			e := fxsegs[k]
			if e.track != t do continue // só os efeitos desta trilha (as de cima aplicam depois)
			if e.kind == FX_CHROMA do continue // chroma vai no segmento (precisa keyar só o clipe, não o fundo)
			gate := export_fx_enable(e)
			ob := fmt.tprintf("fxb%d", k); op := fmt.tprintf("fxp%d", k); ox := fmt.tprintf("fxx%d", k); oo := fmt.tprintf("fxo%d", k)
			fmt.sbprintf(&fb, "[%s]split[%s][%s];", vlabel, ob, op)
			if e.kind == FX_DISTORT && fx_xin[k] >= 0 {
				// EXATO: remap pelos mapas (mesma matemática do shader). rgb24 antes, como no per-seg.
				fmt.sbprintf(&fb, "[%s]format=rgb24[%spf];[%spf][%d:v][%d:v]remap[%s];", op, op, op, fx_xin[k], fx_yin[k], ox)
			} else {
				fmt.sbprintf(&fb, "[%s]", op)
				export_emit_track_fx(&fb, e, k, W, H)
				fmt.sbprintf(&fb, "[%s];", ox)
			}
			fmt.sbprintf(&fb, "[%s][%s]overlay=0:0:%s:eof_action=pass[%s];", ob, ox, gate, oo)
			vlabel = oo
		}
	}
	} // else: caminho compose (canvas+overlay)
	// Clipes separados recortam o composto final, preservando overlays, textos e efeitos.
	if export_range_on {
		fmt.sbprintf(&fb, "[%s]trim=%.3f:%.3f,setpts=PTS-STARTPTS[vrange];", vlabel, range_start, range_end)
		vlabel = "vrange"
	}
	// prévia SEMPRE: 2º ramo rgb24 pelo stdout. fps=8 ANTES do scale (menos pixels).
	// Este ffmpeg NÃO tem o filtro `fifo` (N-123074: "No such filter: 'fifo'") — usá-lo
	// derrubava TODA exportação. O desacoplo fica no pipe de 1 MB + thread que drena
	// antes do ffmpeg subir (start_export).
	fmt.sbprintf(&fb, "[%s]split=2[vmain][vprv];[vmain]format=yuv420p[vout];[vprv]fps=8,scale=%d:%d:flags=fast_bilinear:force_original_aspect_ratio=decrease,pad=%d:%d:(ow-iw)/2:(oh-ih)/2,format=rgb24[vpout]",
		vlabel, PREV_W, PREV_H, PREV_W, PREV_H)
	}

	// áudio: cada segmento com áudio não-mudo → trim/volume/fade/adelay → amix
	ac := 0
	for i in 0 ..< nsegs {
		if seg_inp[i] < 0 do continue
		c := &clips[segs[i].src]
		// src_audio (o arquivo tem faixa de áudio), NÃO has_audio (existe um rl.Music
		// carregado agora): este último é estado do PLAYER e é false durante toda a extração,
		// que só termina dezenas de segundos depois de o clipe aparecer pronto no bin — e
		// para sempre, se a extração falhar. Exportar nesse intervalo entregava um arquivo
		// válido e MUDO, sem erro nem aviso. O ffmpeg do export lê a fonte original, então
		// não depende da extração para nada.
		if !c.src_audio || segs[i].muted || track_muted[segs[i].track] do continue
		sg := segs[i]
		vv := max(0, sg.vol) // 0% é silêncio, como em seg_gain na prévia.
		sp := sg.speed <= 0 ? 1 : sg.speed
		sep := strings.builder_len(fb) > 0 ? ";" : "" // MP3: sem grafo de vídeo, a 1ª cadeia não leva ";"
		// atrim em tempo ABSOLUTO da fonte (o movie preserva os timestamps, então o seek
		// não desloca nada aqui — nada a compensar).
		// exp_ainp: quando o vídeo é um PNG de freeze, o áudio vem noutro movie do arquivo.
		ainp := exp_ainp[i] >= 0 ? exp_ainp[i] : seg_inp[i]
		if ainp >= MOVIE_BASE { m := &exp_movies[ainp - MOVIE_BASE]; m.aend = max(m.aend, sg.in_off + sg.dur*sp) }
		fmt.sbprintf(&fb, "%s%satrim=%.3f:%.3f,asetpts=PTS-STARTPTS,aformat=sample_rates=48000:channel_layouts=stereo,volume=%.3f",
			sep, exp_ain(ainp), sg.in_off, sg.in_off+sg.dur*sp, vv)
		// velocidade: atempo aceita 0.5..2 por estágio; encadeia p/ cobrir 0.25..4.
		// Vem ANTES dos fades p/ que o stream já tenha duração `dur` (tempo de timeline).
		if abs(sp-1) > 0.001 {
			r := sp
			for r > 2.0 + 0.001 { fmt.sbprintf(&fb, ",atempo=2.0"); r /= 2 }
			for r < 0.5 - 0.001 { fmt.sbprintf(&fb, ",atempo=0.5"); r *= 2 }
			fmt.sbprintf(&fb, ",atempo=%.5f", r)
		}
		if sg.fade_in > 0.01  do fmt.sbprintf(&fb, ",afade=t=in:st=0:d=%.3f", sg.fade_in)
		if sg.fade_out > 0.01 do fmt.sbprintf(&fb, ",afade=t=out:st=%.3f:d=%.3f", max(0, sg.dur-sg.fade_out), sg.fade_out)
		fmt.sbprintf(&fb, ",adelay=%.0f:all=1[a%d]", sg.start*1000, ac)
		ac += 1
	}
	if ac > 0 {
		fmt.sbprintf(&fb, ";")
		for k in 0 ..< ac do fmt.sbprintf(&fb, "[a%d]", k)
		// aresample=async=1: o amix+adelay entrega pacotes com PTS/DTS furados no
		// INSTANTE em que um clipe acaba e o próximo começa (corte na timeline).
		// O AAC recusa com "non monotonically increasing dts" / "Queue input is
		// backward in time" e o muxer MP4 morre com -22 (Invalid argument) — o
		// toast só mostrava a última linha ("Terminating thread... -22").
		// first_pts=0 ancora o mix no zero da timeline.
		fmt.sbprintf(&fb, "amix=inputs=%d:normalize=0:dropout_transition=0,aresample=async=1:first_pts=0", ac)
		if export_range_on do fmt.sbprintf(&fb, ",atrim=%.3f:%.3f,asetpts=PTS-STARTPTS", range_start, range_end)
		fmt.sbprintf(&fb, "[aout]")
	}

	if !want_video && ac == 0 { set_toast("Nada de áudio para exportar"); return nil, "", false } // MP3 sem áudio

	// FILTERGRAPH POR ARQUIVO, não por argumento. O grafo é de longe a maior coisa da linha
	// de comando (~254 chars por segmento de vídeo, ~134 por faixa de áudio) e o Windows
	// limita a linha inteira a 32767 chars no CreateProcessW: com ~50-64 segmentos e efeitos
	// o comando estourava e o export morria com um "Falha ao iniciar ffmpeg" sem causa.
	// -filter_complex_script lê o mesmo texto de um arquivo, então o tamanho do grafo deixa
	// de contar. O arquivo entra em export_tmp_files e some junto com os PNGs no fim.
	//
	// ffmpeg novo marca esta opção como "deprecated, use -/filter_complex" — e ela fica MESMO
	// assim: -/opt (ler o valor de um arquivo) só existe do ffmpeg 7 p/ cima, e o binário é
	// resolvido pelo PATH, então trocar quebraria em qualquer instalação mais antiga. O aviso
	// de deprecação sai em nível warning e o -loglevel error acima já o silencia.
	// fonte com áudio já sabidamente quebrado: lê o pedaço reparado (ou pede o reparo)
	exp_arep_need = make([dynamic]ARep, context.temp_allocator)
	for &m in exp_movies {
		if !m.a || !slice.contains(export_arep_bad[:], m.path) do continue
		t0, t1 := max(m.seek, 0), m.aend + 1
		if f := export_arep_find(m.path, t0, t1); f != "" { m.arep = f; continue }
		append(&exp_arep_need, ARep{ path = m.path, t0 = t0, t1 = t1 })
	}
	// as fontes movie= vão na FRENTE (só agora se sabe quais streams cada uma usa)
	graph =strings.concatenate({exp_movie_head(), strings.to_string(fb)}, context.temp_allocator)
	fg_path := fmt.tprintf("%s_%d_fgraph.txt", AUDIO_BASE, u32(win.GetCurrentProcessId()))
	if !dry {
		if os.write_entire_file(fg_path, transmute([]u8)graph) != nil {
			set_toast("Falha ao gravar o filtro do export")
			return nil, "", false
		}
		append(&export_tmp_files, strings.clone(fg_path))
	}
	append(&args, "-filter_complex_script", fg_path)
	if want_video do append(&args, "-map", "[vout]")
	if ac > 0     do append(&args, "-map", "[aout]")
	// TETO DE DURAÇÃO no arquivo: se o áudio (amix/atempo) passar de `total` por
	// arredondamento, o muxer espera frames de vídeo que o `color=d=total` já não
	// emite — e a exportação não termina. -t fecha o arquivo na duração da timeline.
	tlim := fmt.tprintf("%.6f", total)
	append(&args, "-t", tlim, "-max_muxing_queue_size", "4096")

	// QUALIDADE: CQ (NVENC) / CRF (x264/x265/VP9) — nº maior = arquivo menor. Auto = alta
	// qualidade LIMITADA por teto de bitrate ≈ o da fonte (não incha além do original).
	cq, crf: string
	switch export_qual {
	case .High:   cq, crf = "23", "20"
	case .Medium: cq, crf = "28", "24"
	case .Low:    cq, crf = "32", "28"
	case .Auto:   cq, crf = "25", "22" // qualidade preservada; o -maxrate abaixo segura o tamanho
	}
	// PRESET DE VELOCIDADE: o CQ/CRF manda no tamanho; o preset manda no TEMPO. Antes tudo
	// ia em NVENC p5 / x264 veryfast — a Média e a Baixa demoravam o mesmo que a Alta.
	// p1 é ~2–3× p5 no mesmo CQ. Média usa p1/ultrafast (o recorte simples agora é
	// limitado pelo decode+encode, não pelo preset). VP9 sem -cpu-used (default 1)
	// era o caminho mais lento do modal — 5/6 deixa o WEBM utilizável.
	nvenc_pr, x26x_pr, vp9_cpu: string
	switch export_qual {
	case .High:   nvenc_pr, x26x_pr, vp9_cpu = "p4", "veryfast", "2"
	case .Medium: nvenc_pr, x26x_pr, vp9_cpu = "p1", "ultrafast", "5"
	case .Low:    nvenc_pr, x26x_pr, vp9_cpu = "p1", "ultrafast", "6"
	case .Auto:   nvenc_pr, x26x_pr, vp9_cpu = "p2", "superfast", "4"
	}
	// codec por FORMATO. NVENC (GPU) vale p/ H.264 e HEVC; VP9 é sempre por software.
	// Média/Baixa: -tune ll (baixa latência) + sem B-frames = mais fps no NVENC.
	nvenc_fast := gpu && export_qual != .High
	switch export_fmt {
	case .MP4:
		if gpu {
			append(&args, "-c:v", "h264_nvenc", "-preset", nvenc_pr, "-cq", cq, "-pix_fmt", "yuv420p", "-r", "30")
			if nvenc_fast do append(&args, "-tune", "ll", "-bf", "0")
		} else {
			append(&args, "-c:v", "libx264", "-preset", x26x_pr, "-crf", crf, "-pix_fmt", "yuv420p", "-r", "30")
		}
	case .HEVC: // -tag:v hvc1 = players (QuickTime/Apple) reconhecem o HEVC no .mp4
		if gpu {
			append(&args, "-c:v", "hevc_nvenc", "-preset", nvenc_pr, "-cq", cq, "-tag:v", "hvc1", "-pix_fmt", "yuv420p", "-r", "30")
			if nvenc_fast do append(&args, "-tune", "ll", "-bf", "0")
		} else {
			append(&args, "-c:v", "libx265", "-preset", x26x_pr, "-crf", crf, "-tag:v", "hvc1", "-pix_fmt", "yuv420p", "-r", "30")
		}
	case .WEBM: // VP9 não tem NVENC utilizável aqui; -b:v 0 = modo CRF puro; row-mt + cpu-used aceleram
		append(&args, "-c:v", "libvpx-vp9", "-crf", crf, "-b:v", "0", "-row-mt", "1", "-cpu-used", vp9_cpu, "-pix_fmt", "yuv420p", "-r", "30")
	case .MP3: // só áudio: descarta o vídeo por completo
		append(&args, "-vn")
	}
	if want_video && export_qual == .Auto {
		// teto = MAIOR bitrate entre as fontes de vídeo na timeline (heurística p/ várias
		// mídias: cada clipe tem o seu; usamos o maior p/ não degradar o mais pesado). Sem
		// bitrate legível (ex.: fonte sem essa info), fica sem teto = comportamento antigo.
		if src := timeline_max_src_bitrate(); src > 0 {
			append(&args, "-maxrate", fmt.tprintf("%d", src), "-bufsize", fmt.tprintf("%d", src*2))
		}
	}
	// áudio: AAC no MP4/HEVC, Opus no WEBM (AAC não entra em .webm), MP3 = codec principal
	if ac > 0 {
		switch export_fmt {
		case .WEBM: append(&args, "-c:a", "libopus", "-b:a", "192k")
		case .MP3:  append(&args, "-c:a", "libmp3lame", "-b:a", export_qual == .High ? "320k" : (export_qual == .Low ? "128k" : "192k"))
		case .MP4, .HEVC: append(&args, "-c:a", "aac", "-b:a", "192k")
		}
	}
	// MP4/MOV recusam DTS negativo/NOPTS (EINVAL -22). make_zero desloca a linha do
	// tempo p/ não estourar o muxer se o amix ainda entregar um pacote no limite.
	if export_fmt == .MP4 || export_fmt == .HEVC do append(&args, "-avoid_negative_ts", "make_zero")
	append(&args, out)
	// 2ª saída SEMPRE (prévia ao vivo): frames rgb24 pelo stdout (pipe:1)
	if want_video {
		append(&args, "-map", "[vpout]", "-an", "-f", "rawvideo", "-pix_fmt", "rgb24", "-t", tlim, "-max_muxing_queue_size", "8192", "pipe:1")
	}
	// REDE DE SEGURANÇA: com o grafo fora da linha, sobram os inputs (um -i por segmento, com
	// o caminho inteiro). Ainda dá p/ estourar com muitos clipes de caminho longo, e o erro do
	// os.process_start seria de novo um "Falha ao iniciar ffmpeg" mudo. Melhor dizer a causa.
	if n := cmdline_len(args); n > CMDLINE_MAX {
		set_toast(rl.TextFormat("Comando longo demais (%d chars, máx %d): use caminhos mais curtos ou menos clipes", i32(n), i32(CMDLINE_MAX)))
		return nil, "", false
	}
	return args, graph, true
}

// NVENC disponível? Roda 1× no startup (depois de init_paths). Codifica 1 frame preto
// — se o encoder abrir, a placa e o driver respondem. Sem isto o checkbox vinha
// ligado por padrão e em máquina sem NVIDIA o ffmpeg morria no primeiro frame com um
// toast críptico ("Cannot load nvcuda.dll" / "No NVENC capable devices found").
// NÃO usar 64×64 (nem 128×128): o NVENC da série 40 recusa com
// "Frame Dimension less than the minimum supported value" e o probe mentia
// "GPU indisponível" numa RTX 4070. Mínimo real do h264_nvenc é ~145×49; 256×144
// fica bem acima e ainda é 1 frame barato.
probe_nvenc :: proc() -> bool {
	_, state, e := exec_capture([]string{
		"ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi",
		"-i", "color=c=black:s=256x144:d=0.04", "-frames:v", "1",
		"-c:v", "h264_nvenc", "-f", "null", "-",
	})
	return e == nil && state.exited && state.exit_code == 0
}

// Evita sobrescrever uma exportação existente: acrescenta _1, _2, ... ao nome.
export_unique_path :: proc(path: string) -> string {
	if !os.exists(path) do return strings.clone(path)
	base := path
	ext := ""
	if dot := strings.last_index_byte(base, '.'); dot > 0 {
		ext = base[dot:]
		base = base[:dot]
	}
	for i := 1; ; i += 1 {
		candidate := fmt.tprintf("%s_%d%s", base, i, ext)
		if !os.exists(candidate) do return strings.clone(candidate)
	}
}

individual_clip_count :: proc() -> int {
	base := MAXV
	for i in 0 ..< nsegs {
		if !seg_ready(i) || is_audio_track(segs[i].track) || clips[segs[i].src].is_text || clips[segs[i].src].is_audio do continue
		base = min(base, segs[i].track)
	}
	if base == MAXV do return 0
	n := 0
	for i in 0 ..< nsegs do if seg_ready(i) && segs[i].track == base && !clips[segs[i].src].is_text && !clips[segs[i].src].is_audio do n += 1
	return n
}

queue_individual_exports :: proc(dir, base: string, gpu: bool) {
	for item in export_queue do delete(item.path)
	clear(&export_queue)
	export_queue_pos = 0
	track := MAXV
	for i in 0 ..< nsegs {
		if !seg_ready(i) || is_audio_track(segs[i].track) || clips[segs[i].src].is_text || clips[segs[i].src].is_audio do continue
		track = min(track, segs[i].track)
	}
	if track == MAXV { set_toast("Nenhum clipe de vídeo para exportar"); return }
	idx: [MAX_SEGS]int
	n := 0
	for i in 0 ..< nsegs do if seg_ready(i) && segs[i].track == track && !clips[segs[i].src].is_text && !clips[segs[i].src].is_audio { idx[n] = i; n += 1 }
	for a in 1 ..< n {
		v := idx[a]
		j := a
		for j > 0 && segs[idx[j-1]].start > segs[v].start { idx[j] = idx[j-1]; j -= 1 }
		idx[j] = v
	}
	for k in 0 ..< n {
		sg := segs[idx[k]]
		path := export_unique_path(fmt.tprintf("%s/%s_%03d%s", dir, base, k+1, export_fmt_ext(export_fmt)))
		append(&export_queue, ExportItem{path, sg.start, sg.start + sg.dur})
	}
	export_queue_gpu = gpu
	export_queue_active = len(export_queue) > 0
	if export_queue_active {
		export_range_on = true
		export_range_start = export_queue[0].start
		export_range_end = export_queue[0].end
		queue_export(export_queue[0].path, gpu)
	}
}

// enfileira o export p/ o próximo update (o botão do modal só marca o pedido).
queue_export :: proc(out: string, gpu: bool) {
	if intrinsics.atomic_load(&export_run) { set_toast("Exportação já em andamento"); return }
	if export_pending_path != "" do delete(export_pending_path)
	export_pending_path = export_unique_path(out)
	export_pending_gpu = gpu
	export_pending = true
}

// monta o comando e dispara o ffmpeg. Respeita trilhas/transform/proporção/cortes/
// volume/fades/mixagem. Renderiza a partir dos ARQUIVOS-fonte (resolução cheia).
start_export :: proc(out: string, gpu: bool) {
	if intrinsics.atomic_load(&export_run) { set_toast("Exportação já em andamento"); return }
	// GPU pedida sem NVENC: cai p/ CPU na hora (sem tentar e falhar). O checkbox pode
	// ter ficado ligado de uma sessão anterior ou o driver caiu depois do probe.
	use_gpu := gpu && (export_fmt == .MP4 || export_fmt == .HEVC)
	if use_gpu && !export_nvenc_ok {
		use_gpu = false
		export_gpu = false
		set_toast("NVENC indisponível — exportando por CPU")
	}
	args, _, built := export_build_args(out, use_gpu)
	if !built do return // o motivo já foi ao toast lá dentro
	// áudio de fonte quebrada sem pedaço reparado: repara primeiro, o render vem depois
	if len(exp_arep_need) > 0 { export_arep_begin(out, gpu); return }
	// só agora publica a saída: se a montagem falhasse, export_out (usado pelo "Abrir
	// pasta" da conclusão) ficaria apontando p/ um arquivo que nunca foi criado.
	// Clona ANTES de soltar: os retries chamam start_export(export_out, …) — `out` É o antigo.
	o := strings.clone(out)
	if export_out != "" do delete(export_out)
	export_out = o
	// fontes de áudio deste render: se ele morrer com decode quebrado, são elas que vão p/ reparo
	for p in export_last_apaths do delete(p)
	clear(&export_last_apaths)
	for m in exp_movies do if m.a && m.arep == "" && !slice.contains(export_last_apaths[:], m.path) {
		append(&export_last_apaths, strings.clone(m.path))
	}
	total := export_range_on ? export_range_end - export_range_start : timeline_dur()
	W, H := export_dims()
	want_video := export_fmt != .MP3

	export_arep_run = false
	export_total = total
	if !export_spawn(args[:], want_video) do return
	export_used_gpu = use_gpu
	if want_video do set_toast(rl.TextFormat("Exportando %dx%d%s...", i32(W), i32(H), use_gpu ? cstring(" (GPU)") : cstring("")))
	else          do set_toast("Exportando áudio (MP3)...")
}

// sobe o ffmpeg com o stderr (-progress + erros) na export_worker e, se `want_video`, a
// prévia rgb24 pelo stdout. export_total já deve estar certo (o worker lê na hora).
export_spawn :: proc(args: []string, want_video: bool) -> bool {
	// prévia (stdout) com buffer de 1 MB: 1 frame rgb24 dela tem ~380 KB, e no buffer padrão
	// do pipe (~4-64 KB) o ffmpeg bloqueava a cada quadro esperando a thread drenar
	p, pr, gr, pe := spawn(args, stdout = want_video, stderr = true, out_size = want_video ? 1 << 20 : 0)
	if pe != nil {
		// pe costuma ser "executable file not found" quando o ffmpeg sumiu do PATH —
		// antes virava um toast mudo e o usuário não sabia o que instalar/onde olhar.
		set_toast(rl.TextFormat("Falha ao iniciar ffmpeg: %v", pe))
		return false
	}
	export_r = gr; export_prev_r = pr
	intrinsics.atomic_store(&export_prev_pub, -1)
	intrinsics.atomic_store(&export_prev_seq, 0)
	export_prev_last = 0; export_prev_wslot = 0
	export_prev_thr = nil
	if want_video {
		if export_prev_a == nil { export_prev_a = make([]u8, PREV_BYTES); export_prev_b = make([]u8, PREV_BYTES) }
		if !export_prev_tex_ok {
			img := rl.GenImageColor(PREV_W, PREV_H, rl.BLACK)
			rl.ImageFormat(&img, .UNCOMPRESSED_R8G8B8)
			export_prev_tex = rl.LoadTextureFromImage(img)
			rl.UnloadImage(img)
			export_prev_tex_ok = export_prev_tex.id != 0
		}
		// o 1º quadro cabe no buffer de 1 MB: o ffmpeg não espera a thread existir
		export_prev_thr = thread.create_and_start(export_preview_worker)
	}
	export_job = make_kill_job()
	if export_job != nil do AssignProcessToJobObject(export_job, win.HANDLE(p.handle))
	sync.mutex_lock(&export_ps_mu); export_ps = p; export_ps_ok = true; sync.mutex_unlock(&export_ps_mu)
	export_pct = 0; export_ok = false
	export_err_n = 0 // erro da exportação ANTERIOR não vale para esta
	export_bad_data = false
	export_paused = false; export_cancel = false
	intrinsics.atomic_store(&export_run, true)
	export_was_running = true // garante que o bloco de conclusão rode mesmo se o clique de cancelar der early-return
	export_thr = thread.create_and_start(export_worker)
	return true
}

// pedaço reparado de `path` que cobre [t0, t1] inteiro ("" = nenhum)
export_arep_find :: proc(path: string, t0, t1: f32) -> string {
	for r in export_arep_done do if r.path == path && r.t0 <= t0 + 0.01 && r.t1 >= t1 - 0.01 do return r.file
	return ""
}

// render morreu com decode quebrado: as fontes de áudio dele passam a ser lidas de pedaços
// reparados. false = nenhuma fonte nova (todas já vinham reparadas: o problema é outro).
export_arep_mark_bad :: proc() -> bool {
	added := false
	for p in export_last_apaths do if !slice.contains(export_arep_bad[:], p) {
		append(&export_arep_bad, strings.clone(p))
		added = true
	}
	return added
}

// fase de reparo: um ffmpeg por pedaço pedido pelo build (exp_arep_need), em sequência, no
// mesmo encanamento do render (overlay, cancelar, pausar, job que morre com o app).
export_arep_begin :: proc(out: string, gpu: bool) {
	o := strings.clone(out)
	if export_arep_out != "" do delete(export_arep_out)
	export_arep_out = o
	export_arep_gpu = gpu
	export_arep_drop_todo()
	pid := u32(win.GetCurrentProcessId())
	for r in exp_arep_need {
		export_arep_seq += 1
		append(&export_arep_todo, ARep{
			path = strings.clone(r.path), t0 = r.t0, t1 = r.t1,
			file = fmt.aprintf("%s_%d_arep%d.mka", AUDIO_BASE, pid, export_arep_seq),
		})
	}
	export_arep_pos = 0
	export_arep_next()
}

export_arep_next :: proc() {
	r := export_arep_todo[export_arep_pos]
	// -ss/-to como opção de INPUT (tempo da fonte, o mesmo do seek_point); -copyts preserva o
	// PTS absoluto. -max_error_rate 1: frame ruim nunca vira código de saída ≠ 0 aqui.
	args := []string{
		"ffmpeg", "-y", "-nostdin", "-hide_banner", "-loglevel", "error",
		"-progress", "pipe:2", "-nostats", "-max_error_rate", "1",
		"-ss", fmt.tprintf("%.3f", r.t0), "-to", fmt.tprintf("%.3f", r.t1), "-copyts", "-i", r.path,
		"-vn", "-sn", "-dn", "-af", "aresample=async=1", "-c:a", "flac", r.file,
	}
	export_arep_run = true
	export_total = 0 // out_time com -copyts é o PTS absoluto: o % sai da contagem de pedaços
	if !export_spawn(args, false) { export_arep_run = false; export_arep_drop_todo(); return }
	export_pct = f32(export_arep_pos) / f32(len(export_arep_todo))
	set_toast(rl.TextFormat("Áudio corrompido na fonte — reparando trecho %d de %d…", i32(export_arep_pos+1), i32(len(export_arep_todo))))
}

// (main) o ffmpeg de um pedaço terminou: próximo pedaço, ou o render de volta
export_arep_finish :: proc() {
	export_arep_run = false
	if export_cancel { set_toast("Exportação cancelada"); export_arep_drop_todo(); return }
	if !export_ok {
		if export_err_n > 0 do set_toast(rl.TextFormat("Falha ao reparar o áudio: %s", cs(string(export_err[:export_err_n]))))
		else                do set_toast("Falha ao reparar o áudio")
		export_arep_drop_todo()
		return
	}
	r := &export_arep_todo[export_arep_pos]
	append(&export_arep_done, r^)
	r^ = {} // strings agora são do done
	export_arep_pos += 1
	if export_arep_pos < len(export_arep_todo) { export_arep_next(); return }
	clear(&export_arep_todo)
	start_export(export_arep_out, export_arep_gpu)
}

// descarta a fila (e os arquivos dos pedaços que não chegaram ao fim)
export_arep_drop_todo :: proc() {
	for r in export_arep_todo {
		if r.file != "" do os.remove(r.file)
		delete(r.path); delete(r.file)
	}
	clear(&export_arep_todo)
}

// close_now: apaga os pedaços reparados (o Job já matou o ffmpeg que escrevia um deles)
export_arep_cleanup :: proc() {
	for r in export_arep_done do os.remove(r.file)
	for r in export_arep_todo do if r.file != "" do os.remove(r.file)
}

// pausa/retoma a exportação suspendendo o processo ffmpeg (as threads de leitura só
// ficam esperando os pipes — sem dado, sem deadlock; retoma e o ffmpeg continua).
export_toggle_pause :: proc() {
	if !intrinsics.atomic_load(&export_run) do return
	sync.mutex_lock(&export_ps_mu); defer sync.mutex_unlock(&export_ps_mu)
	if !export_ps_ok do return // o worker já entrou no process_wait: o handle morreu
	if export_paused { NtResumeProcess(win.HANDLE(export_ps.handle)); export_paused = false }
	else            { NtSuspendProcess(win.HANDLE(export_ps.handle)); export_paused = true }
}

// cancela: mata o ffmpeg (pipes -> EOF -> workers terminam). O bloco de conclusão
// no update apaga o arquivo parcial e avisa (não trata como falha).
export_do_cancel :: proc() {
	if !intrinsics.atomic_load(&export_run) do return
	export_cancel = true
	sync.mutex_lock(&export_ps_mu); defer sync.mutex_unlock(&export_ps_mu)
	if !export_ps_ok do return // já terminou sozinho: nada a matar (e o handle já foi fechado)
	if export_paused { NtResumeProcess(win.HANDLE(export_ps.handle)); export_paused = false } // retoma p/ matar limpo
	_ = os.process_kill(export_ps)
}

// garante que o caminho termine com `ext` (ex.: ".ovp")
ensure_ext :: proc(path, ext: string) -> string {
	if strings.has_suffix(strings.to_lower(path, context.temp_allocator), ext) do return path
	return fmt.tprintf("%s%s", path, ext)
}
