package main

// Testes da EXPORTAÇÃO. Rodar junto com o resto:
//
//   odin test src -out:tests.exe -define:ODIN_TEST_THREADS=1 -define:INVARIANTS=true
//
// Por que estes testes existem: erro no export falha em SILÊNCIO. O ffmpeg aceita
// um filtergraph com o trim deslocado sem reclamar — sai um arquivo perfeitamente
// válido, com o áudio fora do lugar. Não há exceção, código de saída != 0, nem
// nada na tela: só o usuário percebendo depois. Então o que dá p/ checar sem rodar
// o ffmpeg (a matemática dos trechos e o texto do grafo) é checado aqui.
//
// Usa o t_reset() do segs_test.odin (mesmo package): 2 fontes falsas de 100s.

import "core:testing"
import "core:strings"
import "core:strconv"
import "core:fmt"
import "core:os"

// ---------- seg_src_span: trecho da FONTE consumido por um segmento ----------
// Alimenta o `-ss` do input E o `trim` do filtro. Se os dois divergissem, o vídeo
// sairia deslocado sem erro nenhum — daí ser fonte única da verdade.

@(test)
span_sem_transicao :: proc(t: ^testing.T) {
	t_reset()
	si := add_seg(0, 0, 10, 5) // fonte 0, timeline em 0, in_off 10, dur 5
	t0, t1, fh, tl := seg_src_span(si, 0, 0)
	testing.expect(t, t_feq(t0, 10), "sem transição o trecho começa no in_off")
	testing.expect(t, t_feq(t1, 15), "e termina em in_off+dur")
	testing.expect(t, fh == 0 && tl == 0, "sem handles não há nada p/ congelar")
}

@(test)
span_velocidade_consome_o_dobro :: proc(t: ^testing.T) {
	t_reset()
	si := add_seg(0, 0, 10, 5)
	segs[si].speed = 2 // 5s de timeline saem de 10s de fonte
	t0, t1, _, _ := seg_src_span(si, 0, 0)
	testing.expect(t, t_feq(t0, 10) && t_feq(t1, 20), "speed=2 consome dur*2 da fonte")
	segs[si].speed = 0.5 // câmera lenta: 5s de timeline saem de 2.5s de fonte
	_, t1s, _, _ := seg_src_span(si, 0, 0)
	testing.expect(t, t_feq(t1s, 12.5), "speed=0.5 consome dur/2 da fonte")
}

@(test)
span_handles_com_folga :: proc(t: ^testing.T) {
	t_reset()
	si := add_seg(0, 0, 10, 5) // sobra fonte dos 2 lados (clipe tem 100s)
	t0, t1, fh, tl := seg_src_span(si, 1, 1)
	testing.expect(t, t_feq(t0, 9), "há footage antes do in-point: o trecho recua o handle inteiro")
	testing.expect(t, t_feq(t1, 16), "e avança o handle inteiro depois do out-point")
	testing.expect(t, fh == 0 && tl == 0, "com folga dos 2 lados nada é congelado")
}

@(test)
span_handle_curto_congela_o_resto :: proc(t: ^testing.T) {
	t_reset()
	si := add_seg(0, 0, 0.5, 5) // in_off 0.5: só meio segundo de footage antes
	t0, _, fh, _ := seg_src_span(si, 2, 0)
	testing.expect(t, t_feq(t0, 0), "não dá p/ recuar além do começo da fonte")
	testing.expect(t, t_feq(fh, 1.5), "o que faltou do handle vira congelamento (tpad)")

	sj := add_seg(1, 20, 95, 5) // termina exatamente no fim da fonte de 100s
	_, t1, _, tl := seg_src_span(sj, 0, 2)
	testing.expect(t, t_feq(t1, 100), "não dá p/ avançar além do fim da fonte")
	testing.expect(t, t_feq(tl, 2), "a cauda inteira do handle vira congelamento")
}

@(test)
span_imagem_sempre_do_zero :: proc(t: ^testing.T) {
	t_reset()
	clips[0].is_img = true
	si := add_seg(0, 0, 10, 5) // in_off é ignorado: o input é um frame em loop
	t0, t1, fh, tl := seg_src_span(si, 1, 1)
	testing.expect(t, t_feq(t0, 0), "imagem entra em loop desde 0, ignorando o in_off")
	testing.expect(t, t_feq(t1, 7), "e dura dur+handles")
	testing.expect(t, fh == 0 && tl == 0, "imagem nunca congela: o loop cobre qualquer handle")
}

// A INVARIANTE que protege a sincronia: o material entregue ao filtro é sempre
// exatamente o que o segmento precisa. Trecho lido da fonte + o que for congelado
// nas pontas tem de bater com dur*speed + os dois handles — em QUALQUER combinação
// de folga. Se esta conta furar, o trim recorta um pedaço que não corresponde ao
// tempo pedido e a exportação sai dessincronizada, sem nenhum aviso.
@(test)
span_conserva_a_duracao :: proc(t: ^testing.T) {
	Caso :: struct { in_off, dur, speed, hd, tl: f32 }
	casos := []Caso{
		{10,   5, 1,   0,   0  }, // sem transição
		{10,   5, 1,   1,   1  }, // handles com folga dos 2 lados
		{0.5,  5, 1,   2,   0  }, // cabeça curta
		{95,   5, 1,   0,   2  }, // cauda no fim exato da fonte
		{0,    5, 1,   1.5, 1.5}, // in-point no 0: nenhuma folga na cabeça
		{10,   5, 2,   0,   0  }, // 2x
		{10,   5, 0.5, 1,   1  }, // câmera lenta com handles
		{0.25, 4, 1,   3,   3  }, // as duas pontas curtas ao mesmo tempo
	}
	for cs, k in casos {
		t_reset()
		si := add_seg(0, 0, cs.in_off, cs.dur)
		segs[si].speed = cs.speed
		t0, t1, fh, tl := seg_src_span(si, cs.hd, cs.tl)
		pedido := cs.dur*cs.speed + cs.hd + cs.tl
		entregue := (t1 - t0) + fh + tl
		testing.expectf(t, t_feq(entregue, pedido),
			"caso %d: fonte %.3f..%.3f + congelado %.3f/%.3f = %.3f, mas o segmento pede %.3f",
			k, t0, t1, fh, tl, entregue, pedido)
		// e nunca sai dos limites da fonte (ffmpeg não erra por isso — só entrega menos)
		testing.expectf(t, t0 >= -0.001, "caso %d: trecho começa antes do 0 da fonte (%.3f)", k, t0)
		testing.expectf(t, t1 <= clips[0].dur + 0.001, "caso %d: trecho passa do fim da fonte (%.3f)", k, t1)
	}
}

// ---------- montagem do comando (export_build_args em modo dry) ----------
// dry = sem disco e sem GL; o comando montado é o MESMO do export de verdade, então dá
// p/ conferir o texto do grafo aqui. As fontes são falsas (path/dur/src_audio), o que
// basta: nada nesta montagem abre os arquivos.
// Nestes cenários (sem texto nem distorção) cada segmento vira um movie= na ordem do
// add_seg, então "[mv1]"/"[ma1]" são o vídeo/áudio do segundo add_seg.

// 3 fontes de vídeo com áudio, 100s cada, saída 1920x1080
t_export_reset :: proc() {
	t_reset()
	canvas_blur = false
	canvas_blur_amount = 0.5
	nclips = 3
	for i in 0 ..< 3 {
		clips[i] = Clip{}
		clips[i].probed = true
		clips[i].dur = 100
		clips[i].src_audio = true // a FONTE tem faixa de áudio — é o que o export consulta
		clips[i].vw = 1920; clips[i].vh = 1080
	}
	clips[0].path = "A.mp4"; clips[1].path = "B.mp4"; clips[2].path = "C.mp4"
	for i in 0 ..< MAXTRACKS do track_hidden[i] = false
	proj_w = 1920; proj_h = 1080
	export_fmt = .MP4
	export_qual = .Medium // NÃO usar .Auto aqui: ela roda ffprobe nas fontes
	// prévia ao vivo é sempre ligada (ramo vpout + pipe:1)
}

// monta e devolve (args, grafo); falha o teste se a montagem for recusada.
// O grafo vem pelo RETORNO, não de dentro de args: ele viaja num arquivo
// (-filter_complex_script) para não estourar o limite da linha de comando do Windows.
t_build :: proc(t: ^testing.T) -> (args: [dynamic]string, graph: string) {
	ok: bool
	args, graph, ok = export_build_args("saida.mp4", false, true)
	if !testing.expect(t, ok, "a montagem do comando foi recusada") do return
	testing.expect(t, t_has(args, "-filter_complex_script"), "comando sem -filter_complex_script")
	return
}

// o comando contém este argumento?
t_has :: proc(args: [dynamic]string, flag: string) -> bool {
	for a in args do if a == flag do return true
	return false
}

// valor do argumento seguinte a `flag` (primeira ocorrência)
t_arg_after :: proc(args: [dynamic]string, flag: string) -> (string, bool) {
	for a, i in args do if a == flag && i+1 < len(args) do return args[i+1], true
	return "", false
}

t_joined :: proc(args: [dynamic]string) -> string {
	return strings.join(args[:], " ", context.temp_allocator)
}

// lê um número no começo de `s`; devolve o valor e quantos bytes consumiu
t_num_head :: proc(s: string) -> (v: f32, n: int, ok: bool) {
	for n < len(s) && (s[n] == '.' || s[n] == '-' || (s[n] >= '0' && s[n] <= '9')) do n += 1
	v, ok = strconv.parse_f32(s[:n])
	return
}

// intervalo "A:B" logo depois de `prefix` — t_range(g, "[mv0]trim=") -> (60, 70)
t_range :: proc(s, prefix: string) -> (a, b: f32, ok: bool) {
	i := strings.index(s, prefix)
	if i < 0 do return
	p := i + len(prefix)
	na, n1, ok1 := t_num_head(s[p:])
	if !ok1 || p+n1 >= len(s) || s[p+n1] != ':' do return
	nb, _, ok2 := t_num_head(s[p+n1+1:])
	if !ok2 do return
	return na, nb, true
}

// seek_point do k-ésimo movie= do grafo (ordem de aparição)
t_seek :: proc(g: string, k: int) -> (v: f32, ok: bool) {
	s := g
	for n := 0; ; n += 1 {
		i := strings.index(s, "seek_point=")
		if i < 0 do return
		s = s[i + len("seek_point="):]
		if n == k {
			v, _, ok = t_num_head(s)
			return
		}
	}
}

// O ACOPLAMENTO CENTRAL: o seek da fonte e o `trim` do filtro saem os DOIS do
// seg_src_span. O seek pula direto pro trecho (sem ele o ffmpeg decodifica desde o
// segundo zero — medido: >120s só p/ COMEÇAR num trecho aos 60min de um arquivo de 4h)
// e o trim recorta em tempo ABSOLUTO da fonte. Divergir = vídeo deslocado, sem erro.
@(test)
graph_ss_casa_com_o_trim :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 60, 10) // trecho 60..70 da fonte
	_, g := t_build(t)
	v, has := t_seek(g, 0)
	testing.expect(t, has, "fonte sem seek_point: o ffmpeg decodificaria desde o segundo zero")
	a, b, ok := t_range(g, "[mv0]trim=")
	testing.expect(t, ok, "grafo sem trim de vídeo")
	testing.expectf(t, t_feq(a, 60) && t_feq(b, 70), "trim deveria ser 60..70, veio %.3f..%.3f", a, b)
	testing.expectf(t, t_feq(v, a - 2), "seek (%.3f) tem de ser o início do trim (%.3f) menos o recuo de keyframe", v, a)
}

// Trechos de arquivo entram por movie= (decodificação sob demanda), NUNCA por um
// `-ss -copyts -i` por segmento: com ~4 trechos da mesma live o agendador do ffmpeg
// lia todos os inputs em paralelo e o concat travava na troca de segmento (0% CPU,
// exportação parada para sempre). O movie mantém o tempo absoluto como o -copyts.
@(test)
graph_trechos_de_arquivo_vem_por_movie :: proc(t: ^testing.T) {
	t_export_reset()
	for k in 0 ..< 5 do add_seg(0, f32(k)*10, f32(k)*15, 10)
	args, g := t_build(t)
	testing.expect(t, !t_has(args, "-ss") && !t_has(args, "-copyts"), "seek por input volta a travar o concat")
	testing.expect(t, !t_has(args, "-i"), "vídeo de arquivo não vira -i")
	testing.expectf(t, strings.count(g, "movie=") == 5, "um movie por trecho, veio %d", strings.count(g, "movie="))
	testing.expect(t, strings.contains(g, ":s=dv+da[mvr4][ma4];"), "vídeo e áudio do mesmo movie")
	// live muda de resolução no meio do arquivo: o movie não reconstrói o grafo como o -i,
	// e movie ligado diretamente em scale corrompe frames na troca de resolução (faixas verdes);
	// o `null` antes do scale evita o bug do FFmpeg sem custo.
	testing.expect(t, strings.contains(g, "[mvr4]null,scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2:eval=frame,fps=30[mv4];"),
		"vídeo do movie normalizado quadro a quadro p/ o tamanho do probe + CFR antes do trim")
}

// VFR (gravação de tela): fps antes do trim evita que trim+STARTPTS encurte o clipe e abra
// buraco preto antes do corte; overlay segura o último quadro até o fim da janela enable.
@(test)
graph_vfr_cfr_antes_do_trim_e_overlay_repeat :: proc(t: ^testing.T) {
	t_export_reset()
	s0 := add_seg(0, 0, 27.2, 27.9)
	s1 := add_seg(0, 27.9, 57.7, 21.8)
	segs[s0].py = -0.01 // força caminho composto (overlay)
	segs[s1].py = -0.01
	segs[s1].speed = 0.5 // slow-motion preserva quadros extras antes do trim
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, ":eval=frame,fps=30[mv0];"), "clipe 1x normalizado para 30fps antes do trim")
	testing.expect(t, strings.contains(g, ":eval=frame,fps=60[mv1];"), "clipe 0.5x sobe fps antes do trim para manter fluidez")
	testing.expect(t, strings.contains(g, "[b0][v0]overlay=") && strings.contains(g, ":eof_action=repeat[c0];"),
		"overlay segura o último quadro dentro da janela enable sem piscar preto")
	testing.expect(t, strings.contains(g, "[c0][v1]overlay=") && strings.contains(g, ":eof_action=repeat[c1];"),
		"segundo overlay também usa eof_action=repeat")
}

// o movie não auto-rotaciona como o -i: a rotação do probe vira transpose/flip
@(test)
graph_movie_aplica_rotacao :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 60, 10)
	add_seg(1, 10, 60, 10)
	add_seg(2, 20, 60, 10)
	export_build_args("saida.mp4", false, true) // monta p/ preencher exp_movies
	exp_movies[0].rot = 90; exp_movies[1].rot = 180; exp_movies[2].rot = 270
	h := exp_movie_head()
	testing.expect(t, strings.contains(h, "[mvr0]transpose=clock,scale="), "90° = transpose horário")
	testing.expect(t, strings.contains(h, "[mvr1]hflip,vflip,scale="), "180° = flip duplo")
	testing.expect(t, strings.contains(h, "[mvr2]transpose=cclock,scale="), "270° = transpose anti-horário")
}

// caminho do Windows dentro do grafo: ':' e aspas escapados, barras normalizadas
@(test)
graph_movie_escapa_caminho :: proc(t: ^testing.T) {
	testing.expect_value(t, exp_movie_path(`C:\Vídeos\a.mp4`), `'C\:/Vídeos/a.mp4'`)
	testing.expect_value(t, exp_movie_path(`C:\it's.mp4`), `'C\:/it\'\''s.mp4'`)
}

// ÁUDIO CORROMPIDO NA FONTE: o 1º frame AAC inválido derruba o movie= inteiro. Fonte
// marcada como quebrada → o build pede o pedaço (fase de reparo) e, com ele pronto, lê o
// áudio do pedaço SEM seek (ele já começa no trecho) e o vídeo segue da fonte original.
@(test)
graph_audio_reparado_substitui_o_da_fonte :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 60, 10) // A: fonte 60..70
	add_seg(1, 10, 60, 10) // B: intacta
	append(&export_arep_bad, "A.mp4")
	defer { clear(&export_arep_bad); clear(&export_arep_done) }

	// sem pedaço: o build pede o trecho [seek, fim do atrim + folga] só da fonte quebrada
	export_build_args("saida.mp4", false, true)
	if testing.expectf(t, len(exp_arep_need) == 1, "1 pedaço pedido, veio %d", len(exp_arep_need)) {
		r := exp_arep_need[0]
		testing.expect_value(t, r.path, "A.mp4")
		testing.expectf(t, t_feq(r.t0, 58) && r.t1 >= 70, "pedaço deve cobrir o seek (58) até o fim do atrim (70), veio %.3f..%.3f", r.t0, r.t1)
	}

	// com o pedaço pronto: nada a pedir, áudio vem dele
	append(&export_arep_done, ARep{ path = "A.mp4", file = "rep.mka", t0 = 58, t1 = 71 })
	_, g := t_build(t)
	testing.expect(t, len(exp_arep_need) == 0, "pedaço já existe: nada a reparar")
	testing.expect(t, strings.contains(g, "movie='rep.mka':s=da[ma0];"), "áudio de A sai do pedaço reparado")
	testing.expect(t, strings.contains(g, "movie='A.mp4':seek_point=58.000:s=dv,"), "vídeo de A segue da fonte, só vídeo")
	testing.expect(t, strings.contains(g, "movie='B.mp4':seek_point=58.000:s=dv+da"), "fonte intacta não muda")
	a, b, ok := t_range(g, "[ma0]atrim=")
	testing.expectf(t, ok && t_feq(a, 60) && t_feq(b, 70), "atrim continua em tempo absoluto da fonte (60..70), veio %.3f..%.3f", a, b)
}

// clipe separado: o que não toca o trecho nem entra no comando
@(test)
graph_intervalo_deixa_fora_quem_nao_toca :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	add_seg(1, 10, 0, 10)
	add_seg(2, 20, 0, 10)
	export_range_on = true
	export_range_start = 10; export_range_end = 20
	defer export_range_on = false
	_, g := t_build(t)
	testing.expectf(t, strings.count(g, "movie=") == 1, "só o clipe do meio, veio %d movies", strings.count(g, "movie="))
	testing.expect(t, strings.contains(g, "B.mp4"), "o clipe do trecho entra")
	testing.expect(t, !strings.contains(g, "A.mp4") && !strings.contains(g, "C.mp4"), "os de fora não")
}

// O erro que falha CALADO: vídeo e áudio recortados em trechos diferentes da fonte.
// Sai um arquivo válido, sem aviso nenhum, com o som fora do lugar.
@(test)
graph_audio_e_video_no_mesmo_trecho :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 60, 10)
	add_seg(1, 10, 12.5, 8)
	_, g := t_build(t)
	for k in 0 ..< 2 {
		va, vb, ok1 := t_range(g, fmt.tprintf("[mv%d]trim=", k))
		aa, ab, ok2 := t_range(g, fmt.tprintf("[ma%d]atrim=", k))
		testing.expectf(t, ok1 && ok2, "segmento %d: faltou trim de vídeo ou de áudio", k)
		testing.expectf(t, t_feq(va, aa) && t_feq(vb, ab),
			"segmento %d: vídeo em %.3f..%.3f mas áudio em %.3f..%.3f", k, va, vb, aa, ab)
	}
}

@(test)
graph_volume_zero_preserva_silencio :: proc(t: ^testing.T) {
	t_export_reset()
	defer export_fmt = .MP4
	si := add_seg(0, 0, 0, 5)
	segs[si].vol = 0
	add_seg(1, 5, 0, 5)
	for format in ExportFmt {
		export_fmt = format
		_, g := t_build(t)
		testing.expectf(t, strings.contains(g, "volume=0.000,adelay=0:all=1"), "%v deve manter o primeiro clipe em silêncio", format)
		testing.expectf(t, strings.contains(g, "volume=1.000,adelay=5000:all=1"), "%v deve manter o volume padrão do segundo clipe", format)
	}
}

@(test)
graph_mesma_fonte_soma_cada_segmento :: proc(t: ^testing.T) {
	for offset in ([]f32{0, 0.02, 20}) {
		t_export_reset()
		add_seg(0, 0, 0, 10, 0)
		b := add_seg(0, 0, offset, 10, 1)
		segs[b].vol = 0.5; segs[b].fade_in = 1
		_, g := t_build(t)
		testing.expect(t, strings.count(g, "atrim=") == 2, "cada cópia tem cadeia de áudio própria")
		testing.expect(t, strings.contains(g, "[a0][a1]amix=inputs=2:normalize=0:dropout_transition=0"), "soma sem deduplicar cópias idênticas ou próximas")
		testing.expect(t, strings.contains(g, "volume=0.500,afade=t=in:st=0:d=1.000"), "cada cópia mantém seu ganho e fade")
	}
}


@(test)
graph_adelay_posiciona_na_timeline :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	add_seg(1, 10, 0, 8) // entra aos 10s da timeline
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "adelay=0:all=1"), "o 1º segmento entra sem atraso")
	testing.expect(t, strings.contains(g, "adelay=10000:all=1"), "o 2º entra aos 10000ms")
	testing.expect(t, strings.contains(g, "amix=inputs=2"), "os dois entram no mix")
}

@(test)
graph_velocidade_consome_mais_fonte :: proc(t: ^testing.T) {
	t_export_reset()
	si := add_seg(0, 0, 10, 5)
	segs[si].speed = 4 // 5s de timeline saem de 20s de fonte
	_, g := t_build(t)
	a, b, _ := t_range(g, "[mv0]trim=")
	testing.expectf(t, t_feq(b-a, 20), "a 4x o trim consome 20s de fonte, veio %.3f", b-a)
	aa, ab, _ := t_range(g, "[ma0]atrim=")
	testing.expectf(t, t_feq(ab-aa, 20), "o áudio consome o mesmo trecho, veio %.3f", ab-aa)
	// atempo aceita 0.5..2 por estágio: 4x tem de sair encadeado
	testing.expect(t, strings.count(g, "atempo=") >= 2, "4x precisa de atempo encadeado (2.0 x 2.0)")
}

@(test)
graph_mudo_fica_fora_do_mix :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	b := add_seg(1, 10, 0, 8)
	segs[b].muted = true
	_, g := t_build(t)
	testing.expect(t, !strings.contains(g, "[ma1]"), "segmento mudo sai do grafo de áudio")
	testing.expect(t, !strings.contains(g, "amix=inputs=2"), "sobra uma fonte de áudio só")
	testing.expect(t, strings.contains(g, "[mv1]trim="), "mas o VÍDEO dele continua")

	segs[b].muted = false
	track_muted[segs[b].track] = true
	_, g2 := t_build(t)
	testing.expect(t, !strings.contains(g2, "[ma1]"), "trilha muda também tira o segmento do mix")
	track_muted[segs[b].track] = false
}

@(test)
graph_trilha_oculta_sai_do_video_mas_continua_no_audio :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	add_seg(1, 0, 0, 10, 1) // trilha 1, por cima
	track_hidden[1] = true
	_, g := t_build(t)
	testing.expect(t, !strings.contains(g, "[mv1]trim="), "trilha oculta (olho) sai do vídeo exportado")
	testing.expect(t, strings.contains(g, "[ma1]atrim="), "mas o áudio dela continua no mix")
	testing.expect(t, strings.contains(g, ":s=da[ma1];"), "o movie dela só declara o áudio (saída de vídeo solta derruba o grafo)")
	track_hidden[1] = false
}

// Escala do inspetor: o caminho direto (concat) encaixa cada clipe no canvas inteiro,
// então um clipe só com escala != 100% saía no tamanho cheio. Tem de ir pro overlay.
@(test)
graph_escala_vai_pro_arquivo :: proc(t: ^testing.T) {
	t_export_reset()
	a := add_seg(0, 0, 0, 10)
	segs[a].scale = 0.5
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "color=c=black:s=1920x1080"), "escala precisa do canvas + overlay")
	testing.expect(t, strings.contains(g, "scale=960:540"), "clipe a 50% sai em 960x540")
	testing.expect(t, strings.contains(g, "overlay=x='(main_w-overlay_w)/2"), "centralizado no canvas")

	t_export_reset()
	b := add_seg(0, 0, 0, 10)
	segs[b].scale = 1.5
	_, g2 := t_build(t)
	testing.expect(t, strings.contains(g2, "scale=2880:1620"), "clipe a 150% passa do canvas (o overlay corta)")
}

@(test)
graph_mp3_e_so_audio :: proc(t: ^testing.T) {
	t_export_reset()
	export_fmt = .MP3
	add_seg(0, 0, 60, 10)
	args, g := t_build(t)
	testing.expect(t, !strings.contains(g, "color=c=black"), "MP3 não monta o quadro de vídeo")
	testing.expect(t, !strings.contains(g, "[mv0]"), "MP3 não usa o vídeo da fonte")
	testing.expect(t, strings.contains(g, "[ma0]atrim="), "mas monta o áudio")
	j := t_joined(args)
	testing.expect(t, !strings.contains(j, "[vout]"), "MP3 não mapeia saída de vídeo")
	testing.expect(t, strings.contains(j, "-vn"), "MP3 descarta o vídeo no codec")
	export_fmt = .MP4
}

// Sem -t o muxer espera vídeo depois que o color=d=total acabou (áudio do atempo
// passa uns ms) e a exportação NÃO TERMINA. -nostdin evita o ffmpeg ficar à espera
// de 'q' no stdin herdado da janela.
@(test)
export_tem_teto_de_duracao_e_nostdin :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	args, _ := t_build(t)
	testing.expect(t, t_has(args, "-nostdin"), "sem -nostdin o ffmpeg pode travar no stdin da GUI")
	testing.expect(t, t_has(args, "-t"), "sem -t a exportação pode nunca fechar o arquivo")
	testing.expect(t, t_has(args, "-max_muxing_queue_size"), "fila pequena trava com prévia+áudio")
	// opção de SAÍDA: antes do 1º -i o ffmpeg aborta ("cannot be applied to input url")
	// (vídeo de arquivo entra por movie= no grafo, sem -i: a referência é o
	// -filter_complex_script, que vem depois de todos os -i)
	ii, qi := -1, -1
	for a, i in args {
		if (a == "-i" || a == "-filter_complex_script") && ii < 0 do ii = i
		if a == "-max_muxing_queue_size" && qi < 0 do qi = i
	}
	testing.expect(t, qi > ii && ii >= 0, "max_muxing_queue_size tem de vir DEPOIS dos -i")
}

// Dissolver: a cabeça do clipe de entrada estica d/2 e o -ss tem de acompanhar, senão o
// trim pede material que o input não entregou — a transição sai curta, sem erro nenhum.
@(test)
graph_dissolver_estica_a_cabeca_e_o_ss_acompanha :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 10, 10)       // A: timeline 0..10
	b := add_seg(1, 10, 30, 10) // B: timeline 10..20, encostado em A
	segs[b].trans = 2           // dissolver de 2s centrado no corte: B começa 1s antes
	_, g := t_build(t)
	a, _, ok := t_range(g, "[mv1]trim=")
	testing.expect(t, ok, "grafo sem o trim de B")
	testing.expectf(t, t_feq(a, 29), "B tem handle de sobra: o trim recua 1s (30->29), veio %.3f", a)
	testing.expect(t, strings.contains(g, "fade=t=in"), "o clipe de entrada precisa do fade do dissolver")
	testing.expect(t, strings.contains(g, "fade=t=out"), "e o de saída, do fade complementar")
	// o input de B tem de ter recuado junto (senão o trim pede o que não veio)
	v, _ := t_seek(g, 1)
	testing.expectf(t, t_feq(v, a - 2), "o seek de B (%.3f) tem de sair do mesmo trecho do trim (%.3f)", v, a)
}

@(test)
graph_timeline_vazia_nao_monta :: proc(t: ^testing.T) {
	t_export_reset()
	_, _, ok := export_build_args("saida.mp4", false, true)
	testing.expect(t, !ok, "sem segmentos não há o que exportar")
}

@(test)
export_freeze_trecho_alem_do_video :: proc(t: ^testing.T) {
	t_export_reset()
	clips[0].dur = 100
	clips[0].v_dur = 50
	clips[0].eof_at = 50 // fim real do stream (container mentiu)
	add_seg(0, 0, 60, 10) // in_off=60 > eof_at=50 → zona só-áudio: congela frame
	args, g, ok := export_build_args("saida.mp4", false, true)
	testing.expect(t, ok, "corte além do vídeo tem de montar com freeze (não recusar)")
	testing.expect(t, exp_still[0], "segmento marcado como still/freeze")
	testing.expect(t, exp_ainp[0] >= 0, "áudio vem em input separado do PNG")
	testing.expect(t, strings.contains(g, "loop=-1:size=1"), "grafo usa loop de still")
	_ = args
	// dentro do vídeo: sem freeze
	t_export_reset()
	clips[0].dur = 100
	clips[0].v_dur = 50
	clips[0].eof_at = 50
	add_seg(0, 0, 10, 10) // in_off=10 < 50
	_, _, ok2 := export_build_args("saida.mp4", false, true)
	testing.expect(t, ok2, "corte dentro do vídeo real tem de montar")
	testing.expect(t, !exp_still[0], "dentro do vídeo não usa freeze")
}

@(test)
export_recusa_com_midia_importando :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	add_seg(1, 0, 0, 10) // encosta no primeiro (add_seg acha o vão)
	if _, _, ok := export_build_args("saida.mp4", false, true); !ok {
		testing.expect(t, false, "com as duas mídias prontas a montagem tinha de passar")
		return
	}
	// a fonte de B volta a "importando" (probe em curso): o export NÃO pode seguir e
	// entregar preto no lugar dela — tem de recusar e mandar esperar
	clips[1].probed = false
	testing.expect(t, segs_importing() == 1, "1 segmento com a mídia ainda em probe")
	_, _, ok := export_build_args("saida.mp4", false, true)
	testing.expect(t, !ok, "mídia importando tem de RECUSAR o export, não exportar um buraco preto")

	// mídia que FALHOU é diferente: nunca vai ficar pronta, então não pode travar o export
	clips[1].probed = true; clips[1].failed = true
	testing.expect(t, segs_importing() == 0, "mídia falha não conta como 'importando'")
	_, _, ok2 := export_build_args("saida.mp4", false, true)
	testing.expect(t, ok2, "com a mídia marcada como falha o export segue (sem ela)")
	clips[1].failed = false
}

@(test)
salvar_nao_descarta_segmento_em_probe :: proc(t: ^testing.T) {
	t_export_reset()
	clips[0].path = "A.mp4"; clips[1].path = "B.mp4"; clips[2].path = "C.mp4"
	add_seg(0, 0, 0, 10)
	add_seg(1, 0, 0, 10)
	add_seg(2, 0, 0, 10)
	// a mídia do meio ainda está importando — o .ovp NÃO pode perdê-la em silêncio
	clips[1].probed = false
	txt := save_project_text()
	testing.expect(t, strings.contains(txt, "\nseg 3\n"), "os 3 segmentos têm de ir para o arquivo")
	// e a contagem tem de bater com as linhas realmente emitidas (senão o load lê lixo)
	i := strings.index(txt, "\nseg 3\n")
	body := txt[i + len("\nseg 3\n"):]
	emitidos := 0
	for ln in strings.split_lines_iterator(&body) {
		if ln == "" || !(ln[0] >= '0' && ln[0] <= '9') do break
		emitidos += 1
	}
	testing.expectf(t, emitidos == 3, "cabeçalho diz 3 segmentos, saíram %d", emitidos)

	// mídia REMOVIDA (tombstone) continua fora: idx = -1
	clips[1].probed = true; clips[1].closed = true
	txt2 := save_project_text()
	testing.expect(t, strings.contains(txt2, "\nseg 2\n"), "segmento de mídia removida não é salvo")
	clips[1].closed = false
}

@(test)
ovp_guarda_flags_de_trilha_e_bulge :: proc(t: ^testing.T) {
	t_export_reset()
	si := add_seg(0, 0, 0, 10)
	segs[si].bulge = 0.45
	segs[si].bulge_x = 0.10
	segs[si].bulge_y = -0.20
	segs[si].bulge_r = 0.35
	segs[si].wobble = 0.15
	segs[si].wobble_speed = 2.5
	track_muted[0] = true
	track_locked[2] = true
	track_hidden[1] = true

	txt := save_project_text()
	testing.expect(t, strings.contains(txt, "\ntrackm "), "mute da trilha tem de ir no arquivo")
	testing.expect(t, strings.contains(txt, "\ntrackl "), "lock da trilha tem de ir no arquivo")
	testing.expect(t, strings.contains(txt, "\ntrackv "), "hide da trilha tem de ir no arquivo")

	// limpa o que o usuário veria ao reabrir (sem tocar disco / ffmpeg)
	nsegs = 0
	segs[0] = Seg{}
	for i in 0 ..< MAXTRACKS { track_muted[i] = false; track_locked[i] = false; track_hidden[i] = false }

	p, ok := parse_project_text(txt)
	testing.expect(t, ok, "texto emitido pelo save tem de parsear")
	testing.expect(t, p.muted[0] && !p.muted[1], "trilha 0 muda, as outras não")
	testing.expect(t, p.locked[2] && !p.locked[0], "trilha 2 bloqueada")
	testing.expect(t, p.hidden[1] && !p.hidden[0], "trilha 1 oculta")
	testing.expect(t, p.nseg == 1, "1 segmento no arquivo")
	testing.expect(t, t_feq(p.fields[0][34], 0.45), "bulge")
	testing.expect(t, t_feq(p.fields[0][35], 0.10), "bulge_x")
	testing.expect(t, t_feq(p.fields[0][36], -0.20), "bulge_y")
	testing.expect(t, t_feq(p.fields[0][37], 0.35), "bulge_r")
	testing.expect(t, t_feq(p.fields[0][38], 0.15), "wobble")
	testing.expect(t, t_feq(p.fields[0][39], 2.5), "wobble_speed")
	testing.expect(t, t_feq(p.fields[0][40], 0), "trans_mode padrão = dissolver")

	apply_parsed_project(p)
	testing.expect(t, nsegs == 1 && t_feq(segs[0].bulge, 0.45) && t_feq(segs[0].wobble, 0.15), "apply restaura bulge/wobble")
	testing.expect(t, track_muted[0] && track_locked[2] && track_hidden[1], "apply restaura mute/lock/hide")
}

@(test)
ovp_antigo_sem_flags_nem_bulge_abre_neutro :: proc(t: ^testing.T) {
	t_export_reset()
	// 34 campos (formato anterior): sem bulge e sem trackm/l/v
	old := "OVP1\nar 1.777778\nres 1920 1080\ntracks 3 2\nmedia 1\nA.mp4\nseg 1\n0 0 0.0000 0.0000 10.0000 1.0000 0 0.0000 0.0000 1.0000 0.0000 0.0000 0.0000 1.0000 1.0000 0.0000 0.0000 0.0000 0.0000 0.0000 0.0000 0.0000 0 0.0000 0.0000 0.0000 0.0000 0 0.0000 0.0000 0.0000 0.0000 0.0000 0.0000\n"
	p, ok := parse_project_text(old)
	testing.expect(t, ok && p.nseg == 1, "projeto antigo ainda parseia")
	testing.expect(t, !p.muted[0] && !p.locked[0] && !p.hidden[0], "sem as chaves novas = trilhas ligadas")
	testing.expect(t, p.fields[0][34] == 0 && p.fields[0][38] == 0, "campos ausentes nascem 0 (sem distorção)")
	apply_parsed_project(p)
	testing.expect(t, nsegs == 1 && segs[0].bulge == 0 && segs[0].wobble == 0, "bulge ausente = neutro")
	testing.expect(t, !track_muted[0] && !track_locked[0] && !track_hidden[0], "flags ausentes = desligadas")
}

@(test)
projeto_dirty_sem_segmentos_pede_confirmacao :: proc(t: ^testing.T) {
	t_reset()
	nsegs = 0
	dirty = true
	modal = .None
	pending_action = .None
	should_close = false
	guard_unsaved(.Close)
	testing.expect(t, modal == .Confirm, "efeitos/layout/configuracoes sem Seg tambem precisam de confirmacao")
	testing.expect(t, !should_close, "nao pode fechar antes da resposta do usuario")
	dirty = false; modal = .None; pending_action = .None
}

@(test)
salvar_como_so_troca_caminho_depois_do_sucesso :: proc(t: ^testing.T) {
	clear_proj_path()
	set_proj_path("original.ovp")
	begin_save("novo.ovp")
	testing.expect(t, proj_path == "original.ovp", "destino pendente nao pode substituir o projeto aberto")
	testing.expect(t, save_target == "novo.ovp" && save_pending, "novo destino fica separado ate a escrita")
	save_pending = false
	delete(save_target); save_target = ""
	clear_proj_path()
}

@(test)
ovp_truncado_nao_limpa_projeto_aberto :: proc(t: ^testing.T) {
	t_reset()
	add_seg(0, 0, 0, 5)
	path := "_ovp_truncado_test.ovp"
	data := "OVP1\nmedia 1\n"
	err := os.write_entire_file(path, transmute([]u8)data)
	testing.expect(t, err == nil, "precondicao: criar arquivo truncado")
	if err == nil {
		load_project(path)
		testing.expect(t, nsegs == 1, "arquivo truncado deve ser rejeitado antes de clear_project")
		os.remove(path)
	}
}

// O FILTERGRAPH NÃO PODE VIAJAR NA LINHA DE COMANDO. Ele é a maior coisa do comando e o
// Windows corta em 32767 chars no CreateProcessW: com a timeline cheia o export morria com
// um "Falha ao iniciar ffmpeg" que não dizia nada. Vai por -filter_complex_script.
@(test)
grafo_grande_fica_fora_da_linha_de_comando :: proc(t: ^testing.T) {
	t_export_reset()
	// timeline cheia de segmentos curtos e enfeitados: é o que engorda o grafo de verdade
	// (crop + zoom animado + cor + rotação + fades somam centenas de chars por segmento)
	for k in 0 ..< MAX_SEGS {
		si := add_seg(k % 3, f32(k) * 2, 0, 2)
		if si < 0 do break
		s := &segs[si]
		s.fade_in = 0.2; s.fade_out = 0.2
		s.fx_bright = 0.1; s.fx_contrast = 0.1; s.fx_satur = 0.1; s.fx_temp = 0.1; s.fx_vignette = 0.3
		s.crop_x = 0.1; s.crop_y = 0.1; s.crop_w = 0.8; s.crop_h = 0.8
		s.zoom_anim = true
		s.crop2_x = 0.2; s.crop2_y = 0.2; s.crop2_w = 0.5; s.crop2_h = 0.5
		s.rot = 5; s.scale = 0.9; s.opacity = 0.9
	}
	testing.expectf(t, nsegs == MAX_SEGS, "cenário precisa da timeline cheia, tem %d", nsegs)
	args, g := t_build(t)

	// o grafo destes segmentos passa MUITO do que cabia numa linha de comando
	testing.expectf(t, len(g) > 20000, "grafo de %d segmentos deveria ser enorme, veio com %d chars", nsegs, len(g))
	// e mesmo assim nenhum argumento carrega o grafo: ele está no arquivo do script
	maior := 0
	for a in args do maior = max(maior, len(a))
	testing.expectf(t, maior < len(g), "algum argumento (%d chars) ainda carrega o grafo inteiro", maior)
	// o que sobra na linha de comando cabe folgado no teto do Windows
	n := cmdline_len(args)
	testing.expectf(t, n < CMDLINE_MAX, "linha de comando com %d chars passa do teto de %d", n, CMDLINE_MAX)
	// e o script é passado por caminho de arquivo, não pelo conteúdo
	p, ok := t_arg_after(args, "-filter_complex_script")
	testing.expect(t, ok, "faltou o -filter_complex_script")
	testing.expectf(t, len(p) < 260 && !strings.contains(p, ";"), "o argumento devia ser o caminho do script, veio %d chars", len(p))
}

// o ffmpeg roda com `-progress pipe:2`, então progresso e ERRO saem no mesmo stderr. O
// worker descartava tudo que não era progresso e a causa da falha se perdia — sem console,
// o usuário só via "Falha na exportação". Este é o filtro que separa os dois.
@(test)
progress_line_separa_progresso_de_erro :: proc(t: ^testing.T) {
	testing.expect(t, progress_line("frame=42"), "linha de -progress")
	testing.expect(t, progress_line("out_time_us=1000000"), "chave com underscore também")
	testing.expect(t, progress_line("progress=continue"), "valor não-numérico também")
	// o ffmpeg emite esta em TODO bloco de progresso, uma por stream de saída. Rejeitá-la
	// (a chave tem DÍGITO) fazia ela ser guardada como se fosse o erro, sobrescrevendo a
	// causa real e deixando export_err_n > 0 sempre ligado.
	testing.expect(t, progress_line("stream_0_0_q=29.0"), "chave com dígito ainda é progresso")
	testing.expect(t, !progress_line("[libx264 @ 000001] height not divisible by 2"), "erro do ffmpeg NÃO é progresso")
	testing.expect(t, !progress_line("Conversion failed!"), "erro em texto corrido também não")
	testing.expect(t, !progress_line("saida.mp4: Invalid argument"), "nem erro com caminho antes")
	testing.expect(t, !progress_line(""), "linha vazia não é progresso")
	testing.expect(t, !progress_line("=x"), "sem chave antes do = não é progresso")
}

@(test)
export_err_noise_ignora_rodape_do_muxer :: proc(t: ^testing.T) {
	testing.expect(t, export_err_noise("[out#0/mp4 @ 1] Terminating thread with return code -22 (Invalid argument)"),
		"é o rodapé que escondia a causa")
	testing.expect(t, export_err_noise("[out#0/mp4 @ 1] Task finished with error code: -22 (Invalid argument)"),
		"task finished também é rodapé")
	testing.expect(t, !export_err_noise("[mp4 @ 1] Application provided invalid, non monotonically increasing dts to muxer in stream 1"),
		"a linha do DTS é a causa — tem que ir pro toast")
}

@(test)
export_amix_corrige_timestamp :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	add_seg(1, 10, 0, 8)
	args, g := t_build(t)
	testing.expect(t, strings.contains(g, "amix=inputs=2"), "os dois entram no mix")
	testing.expect(t, strings.contains(g, "aresample=async=1:first_pts=0[aout]"),
		"sem aresample o AAC estoura DTS no corte e o MP4 morre com -22")
	testing.expect(t, t_has(args, "-avoid_negative_ts"), "MP4 precisa de make_zero p/ DTS no limite")
}

// O export monta [N:a] a partir da FONTE ORIGINAL, então nunca dependeu da extração de áudio
// do player — mas consultava c.has_audio, que é "existe um rl.Music carregado agora". Esse
// campo é false durante toda a extração (que no caminho de cache só começa depois de o clipe
// já aparecer PRONTO no bin, e pode levar dezenas de segundos) e para sempre se ela falhar.
// Exportar nesse intervalo entregava um arquivo válido e MUDO, sem erro nem toast — e a
// guarda de recusa não pega, porque segs_importing() olha `probed`, que já é true.
@(test)
export_monta_audio_mesmo_com_a_extracao_pendente :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	clips[0].has_audio = false // player ainda sem rl.Music: a extração não terminou
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "[ma0]"), "a cadeia de áudio da fonte entra no grafo")
	testing.expect(t, strings.contains(g, "[aout]"), "e o amix produz a saída de áudio")
}

// e o contrário continua valendo: fonte SEM faixa de áudio não vira cadeia nenhuma
@(test)
export_nao_inventa_audio_para_fonte_muda :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	clips[0].src_audio = false // arquivo sem stream de áudio (o probe respondeu isso)
	clips[0].has_audio = true  // e o estado do player não pode mandar aqui
	_, g := t_build(t)
	testing.expect(t, !strings.contains(g, "[ma0]"), "sem faixa de áudio na fonte, sem cadeia")
	testing.expect(t, !strings.contains(g, "[aout]"), "e sem saída de áudio")
}

// O zoompan roda sobre o STREAM, que numa transição começa `hd` s ANTES do clipe (pré-roll
// do dissolver) e termina `tl` s depois — e ainda pode levar tpad quando a fonte não tem
// folga. Com a curva sendo `on/N` sobre esse stream, a animação saía adiantada em hd e
// esticada por (dur+hd+tl)/dur, e o smoothstep passava de 1 (deixando de ser monótono: o
// zoom VOLTAVA no fim). A curva tem que ser a mesma do seg_crop_at: clamp((t-start)/dur,0,1).
@(test)
zoompan_anima_sobre_o_clipe_nao_sobre_o_stream :: proc(t: ^testing.T) {
	t_export_reset()
	_ = add_seg(0, 0, 0, 4)   // A
	b := add_seg(1, 4, 0, 3)  // B, encostado em A
	segs[b].trans = 1         // dissolver de 1s no corte A|B -> hd = 0.5 em B
	segs[b].zoom_anim = true
	segs[b].crop_x = 0.1; segs[b].crop_y = 0.1; segs[b].crop_w = 0.5; segs[b].crop_h = 0.5
	segs[b].crop2_x = 0.3; segs[b].crop2_y = 0.3; segs[b].crop2_w = 0.3; segs[b].crop2_h = 0.3
	testing.expect(t, t_feq(seg_trans(b), 1), "o dissolver de 1s vale (senão o teste não exercita o pré-roll)")
	_, g := t_build(t)
	// o deslocamento tem que ser o hd REAL (metade do dissolver) e o divisor, dur
	testing.expect(t, strings.contains(g, "clip((n/30-0.5000)/3.0000"),
		"a curva desconta o pré-roll do dissolver e corre sobre dur")
	testing.expect(t, !strings.contains(g, "(on/"+"105"), "não usa a contagem de frames do stream")
	// sem transição o deslocamento é zero e o divisor continua sendo dur
	t_export_reset()
	c := add_seg(0, 0, 0, 4)
	segs[c].zoom_anim = true
	segs[c].crop_x = 0.1; segs[c].crop_y = 0.1; segs[c].crop_w = 0.5; segs[c].crop_h = 0.5
	segs[c].crop2_x = 0.3; segs[c].crop2_y = 0.3; segs[c].crop2_w = 0.3; segs[c].crop2_h = 0.3
	_, g2 := t_build(t)
	testing.expect(t, strings.contains(g2, "clip((n/30-0.0000)/4.0000"), "sem transição: sem deslocamento, divisor = dur")
	t_assert_kenburns(t, g)
	t_assert_kenburns(t, g2)
}

// ---------- Pan & Zoom: TREMO no arquivo (não só a curva da animação) ----------
// O que deixava o "ampliar" tremido: zoompan vira x/y em int e amostra nearest.
// A prévia é bilinear na GPU. Este ffmpeg não tem interp=linear. A guarda é:
//   1. SUPER >= 4 nas imagens; vídeo >= 2  (1× = 1 px de salto por frame)
//   2. OUT >= 2: zoompan num box maior + lanczos descendo (filtra o nearest)
//   3. gbrp + lanczos imediatamente antes do zoompan (não bilinear, não yuv420)
//   4. x/y com trunc( — round-to-nearest oscilava e virava ziguezague
//   5. nenhum zoompan:interp=  (este ffmpeg rejeita / ignora)

@(test)
zoompan_fatores_nao_descem :: proc(t: ^testing.T) {
	testing.expectf(t, ZOOM_PAN_SUPER >= 4,
		"ZOOM_PAN_SUPER=%d: imagem com ampliar precisa de 4× na fonte", ZOOM_PAN_SUPER)
	testing.expectf(t, ZOOM_PAN_OUT >= 2,
		"ZOOM_PAN_OUT=%d: sem downsample o zoompan entrega nearest no frame final", ZOOM_PAN_OUT)
	testing.expect(t, zoompan_in_mul(true, 784, 1168) >= 4, "JPEG retrato (capitalismo) em 4×")
	testing.expect(t, zoompan_in_mul(true, 1920, 1080) >= 4, "JPEG 1080p em 4×")
	testing.expect(t, zoompan_in_mul(false, 1920, 1080) >= 2, "vídeo 1080p em pelo menos 2×")
	testing.expect(t, zoompan_in_mul(true, 4000, 6000) == 2, "foto enorme: teto 8K, não 16K")
	ow, oh := zoompan_out_wh(1920, 1080)
	testing.expect(t, ow >= 3840 && oh >= 2160, "box do zoompan é 2× o segmento")
}

@(test)
zoompan_presample_e_gbrp_lanczos :: proc(t: ^testing.T) {
	s := zoompan_presample(4)
	testing.expect(t, strings.contains(s, "format=gbrp,"), "gbrp: yuv420 crawlava chroma no pan")
	testing.expect(t, strings.contains(s, "flags=lanczos,zoompan="), "lanczos no upsample; bilinear ainda saltava")
	testing.expect(t, strings.contains(s, "scale=iw*4:ih*4"), "scale usa o fator, não um 2 hardcoded solto")
	testing.expect(t, !strings.contains(s, "bilinear"), "bilinear no supersample não mata o tremor")
}

@(test)
zoompan_emite_supersample_e_trunc :: proc(t: ^testing.T) {
	t_export_reset()
	c := add_seg(0, 0, 0, 8)
	segs[c].zoom_anim = true
	segs[c].crop_x = 0.05; segs[c].crop_y = 0.05; segs[c].crop_w = 0.9; segs[c].crop_h = 0.9
	segs[c].crop2_x = 0.20; segs[c].crop2_y = 0.20; segs[c].crop2_w = 0.5; segs[c].crop2_h = 0.5
	_, g := t_build(t)
	t_assert_kenburns(t, g)
}

// O capitalismo era retrato (784×1168) com Ken Burns em JPEG. zoompan 4× saturava
// a CPU e o NVENC ficava a 0%; scale=eval=frame interpola como a prévia.
@(test)
zoompan_em_retrato_ainda_supersample :: proc(t: ^testing.T) {
	t_export_reset()
	proj_w = 784; proj_h = 1168
	clips[0].is_img = true
	clips[0].src_audio = false
	clips[0].vw = 784; clips[0].vh = 1168
	c := add_seg(0, 0, 0, 27)
	segs[c].zoom_anim = true
	segs[c].crop_x = 0.0; segs[c].crop_y = 0.0; segs[c].crop_w = 1; segs[c].crop_h = 1
	segs[c].crop2_x = 0.15; segs[c].crop2_y = 0.10; segs[c].crop2_w = 0.7; segs[c].crop2_h = 0.7
	_, g := t_build(t)
	testing.expect(t, !strings.contains(g, "zoompan="), "JPEG retrato NÃO usa zoompan (14 MP/frame, GPU a 0%)")
	testing.expect(t, strings.contains(g, "eval=frame"), "ampliar reavalia o scale por frame")
	testing.expect(t, strings.contains(g, "scale=iw*2:ih*2:flags=lanczos"), "JPEG: upsample 2× UMA vez antes do loop")
	t_assert_kenburns(t, g)
}

t_assert_kenburns :: proc(t: ^testing.T, g: string) {
	testing.expect(t, strings.contains(g, "eval=frame"), "Pan & Zoom precisa de scale=eval=frame")
	testing.expect(t, strings.contains(g, "crop="), "pan via crop x/y (reavalia por frame)")
	testing.expect(t, strings.contains(g, "x='trunc("), "x sem trunc")
	testing.expect(t, strings.contains(g, "y='trunc("), "y sem trunc")
	testing.expect(t, !strings.contains(g, "*iw/2)*2"), "trunc(.../2)*2 saltava 2 px — tremor")
	testing.expect(t, !strings.contains(g, "*ih/2)*2"), "idem no eixo y")
	testing.expect(t, strings.contains(g, "flags=lanczos"), "lanczos no downsample some o salto de 1 px")
	testing.expect(t, !strings.contains(g, "eval=frame:flags=fast_bilinear"), "fast_bilinear no Ken Burns tremia")
	testing.expect(t, !strings.contains(g, "zoompan="), "zoompan nearest 4× deixava o NVENC ocioso")
	testing.expect(t, !strings.contains(g, "interp="), "zoompan:interp= não existe neste ffmpeg")
}

// cada `d=1:s=SW x SH:fps=30,scale=DW:DH` tem SW,SH >= ~2× o destino
t_assert_zoompan_desce_2x :: proc(t: ^testing.T, g: string, nz: int) {
	n := 0
	from := 0
	for {
		i := strings.index(g[from:], ":d=1:s=")
		if i < 0 do break
		rest := g[from+i+7:]
		sw, n1, ok1 := t_num_head(rest)
		if !ok1 || n1 >= len(rest) || rest[n1] != 'x' {
			from += i + 7
			continue
		}
		sh, n2, ok2 := t_num_head(rest[n1+1:])
		if !ok2 {
			from += i + 7
			continue
		}
		after := rest[n1+1+n2:]
		if !strings.has_prefix(after, ":fps=30,scale=") {
			from += i + 7
			continue
		}
		rest2 := after[len(":fps=30,scale="):]
		dw, m1, ok3 := t_num_head(rest2)
		if !ok3 || m1 >= len(rest2) || rest2[m1] != ':' {
			testing.expect(t, false, "scale depois do zoompan sem W:H")
			return
		}
		dh, _, ok4 := t_num_head(rest2[m1+1:])
		testing.expect(t, ok4, "scale depois do zoompan sem H")
		testing.expectf(t, int(sw) >= int(dw)*2-2 && int(sh) >= int(dh)*2-2,
			"zoompan s=%dx%d não é 2× o destino %dx%d — downsample sumiu", int(sw), int(sh), int(dw), int(dh))
		testing.expect(t, strings.contains(after, "flags=lanczos"),
			"downsample do zoompan sem lanczos")
		n += 1
		from += i + 7
	}
	testing.expectf(t, n == nz, "achei %d downsamples p/ %d zoompan", n, nz)
}

// Dissolver e fade preto são rampas INDEPENDENTES e com origens diferentes: o dissolver é
// centrado no corte (começa em start - d/2) e o fade preto começa na borda do clipe. A prévia
// aplica os dois e multiplica; o export escolhia `max(tfin, vfin)` e emitia UMA rampa só, e
// aí os dois caminhos divergiam (no instante do corte a prévia mostrava preto e o arquivo,
// 50%). Dois fade:alpha=1 encadeados multiplicam os fatores, então emitir os dois casa.
@(test)
export_emite_dissolver_E_fade_preto_encadeados :: proc(t: ^testing.T) {
	t_export_reset()
	_ = add_seg(0, 0, 0, 4)  // A
	b := add_seg(1, 4, 0, 3) // B, encostado em A
	segs[b].trans = 1        // dissolver de 1s no corte -> rampa em start-0.5, dur 1
	segs[b].vfin  = 1        // fade preto de 1s        -> rampa em start,     dur 1
	testing.expect(t, t_feq(seg_trans(b), 1), "o dissolver de 1s vale (senão o teste não exercita nada)")
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "fade=t=in:st=3.500:d=1.000:alpha=1"), "rampa do DISSOLVER, centrada no corte")
	testing.expect(t, strings.contains(g, "fade=t=in:st=4.000:d=1.000:alpha=1"), "rampa do FADE PRETO, na borda do clipe")
}

// `fade=t=in:st=S` zera TUDO que vem antes de S. Com dissolver + fade preto de entrada no
// mesmo clipe, a rampa do fade preto (st = start do clipe) apagava o lead-in do dissolver —
// o clipe que entra ficava 100% invisível na primeira metade do dissolver no arquivo, enquanto
// a prévia o mostrava surgindo até 50% (ela isenta o lead-in: `if vt >= sg.start`). O `enable`
// põe o filtro em passagem antes de S, que é exatamente a isenção da prévia.
@(test)
fade_preto_de_entrada_nao_apaga_o_lead_in_do_dissolver :: proc(t: ^testing.T) {
	t_export_reset()
	_ = add_seg(0, 0, 0, 4)  // A
	b := add_seg(1, 4, 0, 3) // B, encostado em A
	segs[b].trans = 1        // dissolver de 1s -> rampa em 3.5, o lead-in é [3.5, 4)
	segs[b].vfin  = 1        // fade preto de 1s -> rampa em 4.0
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "fade=t=in:st=4.000:d=1.000:alpha=1:enable='gte(t\\,4.000)'"),
		"a rampa do fade preto fica em passagem durante o lead-in")
	testing.expect(t, strings.contains(g, "fade=t=in:st=3.500:d=1.000:alpha=1,"),
		"e a do dissolver continua sem enable (não há nada antes dela)")
}

// sem dissolver não existe lead-in, e aí o enable seria ruído no grafo.
@(test)
fade_preto_sozinho_nao_ganha_enable :: proc(t: ^testing.T) {
	t_export_reset()
	b := add_seg(0, 0, 0, 5)
	segs[b].vfin = 1
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "fade=t=in:st=0.000:d=1.000:alpha=1"), "a rampa sai")
	// (o `enable` do overlay sai em todo seg — aqui só interessa o do fade)
	testing.expect(t, !strings.contains(g, "alpha=1:enable="), "mas sem enable")
}

// Dissolve orgânico: wipe de tinta (máscara luma). A e B em geq, sem fade limpo.
@(test)
export_aparicao_nao_some_o_clipe_de_saida :: proc(t: ^testing.T) {
	t_export_reset()
	_ = add_seg(0, 0, 0, 4)  // A
	b := add_seg(1, 4, 0, 3) // B
	segs[b].trans = 1
	segs[b].trans_mode = 1
	testing.expect(t, seg_ghost(b), "dissolve orgânico válido")
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "geq="), "máscara no grafo")
	testing.expect(t, strings.count(g, "geq=") >= 2, "A e B têm a máscara de tinta")
	testing.expect(t, strings.contains(g, "sin(X"), "luma orgânica no plano")
	testing.expect(t, strings.contains(g, "1.20"), "limiar da tinta com folga")
	testing.expect(t, strings.contains(g, "(1-("), "A some nas manchas (máscara invertida)")
	testing.expect(t, !strings.contains(g, "hypot"), "não é íris/raio")
	testing.expect(t, !strings.contains(g, "fade=t=out"), "opacidade vai no geq, não no fade")
	testing.expect(t, !strings.contains(g, "fade=t=in:st=3.500"), "sem fade-in cheio de dissolver")
	// geq a full-res no corte ainda travava (2ª transição do capitalismo). Máscara a 1/8
	// + trim só na janela: o RGB fica nítido, o geq vê ~64× menos pixels e só 1s de frames.
	testing.expect(t, strings.contains(g, "trim=3.500:4.500"), "o ramo da máscara só cobre o corte")
	testing.expect(t, strings.contains(g, "alphamerge"), "máscara baixa-res aplicada no RGB cheio")
	testing.expect(t, strings.contains(g, "format=gray,geq=lum="), "geq só no luma da miniatura")
	t_assert_geq_barato(t, g, 1920, 1080)
}

@(test)
export_wipe_esquerda_usa_mascara_e_nao_dissolve :: proc(t: ^testing.T) {
	t_export_reset()
	_ = add_seg(0, 0, 0, 4)
	b := add_seg(1, 4, 0, 3)
	segs[b].trans = 1
	segs[b].trans_mode = TRANS_WIPE_L
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "X/W"), "wipe esquerda usa X/W na máscara")
	testing.expect(t, strings.contains(g, "alphamerge"), "máscara via alphamerge")
	testing.expect(t, strings.contains(g, "(1-("), "A some no lado já revelado")
	testing.expect(t, !strings.contains(g, "fade=t=in:st=3.500"), "wipe não é dissolver de alpha")
	testing.expect(t, !strings.contains(g, "sin(X"), "wipe não é tinta orgânica")
	t_assert_geq_barato(t, g, 1920, 1080)
}

@(test)
export_iris_usa_hypot :: proc(t: ^testing.T) {
	t_export_reset()
	_ = add_seg(0, 0, 0, 4)
	b := add_seg(1, 4, 0, 3)
	segs[b].trans = 1
	segs[b].trans_mode = TRANS_IRIS
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "hypot"), "íris = raio do centro")
	testing.expect(t, strings.contains(g, "alphamerge"), "máscara via alphamerge")
	testing.expect(t, !strings.contains(g, "fade=t=in:st=3.500"), "íris não é dissolver")
}

@(test)
export_deslizar_esquerda_offset_no_overlay :: proc(t: ^testing.T) {
	t_export_reset()
	_ = add_seg(0, 0, 0, 4)
	b := add_seg(1, 4, 0, 3)
	segs[b].trans = 1
	segs[b].trans_mode = TRANS_SLIDE_L
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "if(between(t"), "deslize anima x/y no overlay")
	testing.expect(t, strings.contains(g, "*main_w"), "offset em fração do canvas")
	testing.expect(t, !strings.contains(g, "fade=t=in:st=3.500"), "deslize não dissolve")
	testing.expect(t, !strings.contains(g, "geq="), "deslize não usa geq")
}

@(test)
export_flash_passa_pelo_branco :: proc(t: ^testing.T) {
	t_export_reset()
	_ = add_seg(0, 0, 0, 4)
	b := add_seg(1, 4, 0, 3)
	segs[b].trans = 1
	segs[b].trans_mode = TRANS_FLASH
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "c=white"), "flash usa fade para branco")
	testing.expect(t, !strings.contains(g, "fade=t=in:st=3.500:d=1.000:alpha=1"), "flash não é dissolver de alpha")
}

@(test)
export_zoom_escala_o_clipe_que_entra :: proc(t: ^testing.T) {
	t_export_reset()
	_ = add_seg(0, 0, 0, 4)
	b := add_seg(1, 4, 0, 3)
	segs[b].trans = 1
	segs[b].trans_mode = TRANS_ZOOM
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "eval=frame"), "zoom anima a escala por frame")
	testing.expect(t, strings.contains(g, "0.22+0.78"), "B cresce de ~22% a 100%")
	testing.expect(t, !strings.contains(g, "fade=t=in:st=3.500"), "zoom não dissolve")
}

@(test)
trans_mode_do_painel_mapeia_os_cortes :: proc(t: ^testing.T) {
	testing.expect(t, trans_mode_from_panel(0) == TRANS_DISSOLVE, "tile 0 = dissolver")
	testing.expect(t, trans_mode_from_panel(3) == TRANS_GHOST, "tile 3 = orgânico")
	testing.expect(t, trans_mode_from_panel(4) == TRANS_WIPE_L, "tile 4 = wipe esquerda")
	testing.expect(t, trans_mode_from_panel(14) == TRANS_ZOOM, "tile 14 = zoom")
	testing.expect(t, trans_mode_from_panel(15) == TRANS_SPIN, "tile 15 = giro")
	testing.expect(t, trans_mode_from_panel(16) == TRANS_WHIP, "tile 16 = whip")
	testing.expect(t, trans_mode_from_panel(17) == TRANS_GLITCH, "tile 17 = glitch")
	testing.expect(t, trans_mode_from_panel(21) == TRANS_SHAKE, "tile 21 = tremor")
	testing.expect(t, trans_panel_is_cut(8) && !trans_panel_is_cut(1), "deslizar é de corte; fade in não")
	testing.expect(t, trans_is_mask(TRANS_IRIS) && trans_is_slide(TRANS_SLIDE_U), "famílias")
	testing.expect(t, trans_is_mask(TRANS_CLOCK) && trans_is_slide(TRANS_WHIP), "relógio=máscara, whip=deslize")
}

@(test)
export_giro_usa_rotate :: proc(t: ^testing.T) {
	t_export_reset()
	_ = add_seg(0, 0, 0, 4)
	b := add_seg(1, 4, 0, 3)
	segs[b].trans = 0.4
	segs[b].trans_mode = TRANS_SPIN
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "rotate=a="), "giro anima rotate")
	testing.expect(t, !strings.contains(g, "fade=t=in:st=3.800"), "giro não dissolve")
}

@(test)
export_glitch_usa_rgbashift :: proc(t: ^testing.T) {
	t_export_reset()
	_ = add_seg(0, 0, 0, 4)
	b := add_seg(1, 4, 0, 3)
	segs[b].trans = 0.4
	segs[b].trans_mode = TRANS_GLITCH
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "rgbashift="), "glitch usa rgbashift")
}

@(test)
export_relogio_e_mascara_geq :: proc(t: ^testing.T) {
	t_export_reset()
	_ = add_seg(0, 0, 0, 4)
	b := add_seg(1, 4, 0, 3)
	segs[b].trans = 1
	segs[b].trans_mode = TRANS_CLOCK
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "atan2"), "wipe de relógio")
	testing.expect(t, strings.contains(g, "alphamerge"), "máscara via alphamerge")
}

@(test)
export_zoom_out_cresce_o_clipe_que_sai :: proc(t: ^testing.T) {
	t_export_reset()
	_ = add_seg(0, 0, 0, 4)
	b := add_seg(1, 4, 0, 3)
	segs[b].trans = 1
	segs[b].trans_mode = TRANS_ZOOM_OUT
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "1+0.85"), "A cresce")
	testing.expect(t, strings.contains(g, "1.85-0.85"), "B encolhe")
}

// ---------- transições de EDIT (zoom punch / esticar / pixelizar / negativo / estrobo / desfoque) ----------
// A: 0..4, B: 4..7, corte em 4.000 com janela de 0.4 s (3.800..4.200).
t_edit_build :: proc(t: ^testing.T, mode: int) -> string {
	t_export_reset()
	_ = add_seg(0, 0, 0, 4)
	b := add_seg(1, 4, 0, 3)
	segs[b].trans = 0.4
	segs[b].trans_mode = mode
	_, g := t_build(t)
	return g
}

@(test)
export_zoom_punch_corta_seco_com_desfoque_e_escala :: proc(t: ^testing.T) {
	g := t_edit_build(t, TRANS_ZOOM_BLUR)
	testing.expect(t, strings.contains(g, "*lt(t\\,4.000)"), "A some no corte")
	testing.expect(t, strings.contains(g, "*gte(t\\,4.000)"), "B só aparece no corte")
	testing.expect(t, strings.contains(g, "boxblur=lr="), "desfoque em degraus")
	testing.expect(t, strings.contains(g, "1+0.7000*pow("), "zoom sobe até 1.7× no corte")
	testing.expect(t, !strings.contains(g, "fade=t=in:st=3.800"), "zoom punch não dissolve")
	// um boxblur por degrau e por papel: no máximo EDIT_BLUR_STEPS de cada lado
	n := strings.count(g, "boxblur=")
	testing.expectf(t, n >= 2 && n <= 2*EDIT_BLUR_STEPS, "degraus de desfoque: %d", n)
}

@(test)
export_esticar_so_alarga :: proc(t: ^testing.T) {
	g := t_edit_build(t, TRANS_STRETCH)
	testing.expect(t, strings.contains(g, "(1+2.2000*pow("), "largura estica até 3.2×")
	testing.expect(t, strings.contains(g, "if(between(t\\,3.800\\,4.000)\\,1+0.0000*pow("), "altura não muda")
	// B começa UM quadro antes do corte: o quadro que o overlay mostra no corte pode ter
	// carimbo até 1/30 s antes dele (grade start2 + n/30) e tem de sair já esticado
	testing.expect(t, strings.contains(g, "if(between(t\\,3.967\\,4.200)"), "efeito de B cobre o quadro do corte")
	testing.expect(t, strings.contains(g, "*gte(t\\,4.000)"), "corte seco")
}

@(test)
export_pixelizar_volta_em_neighbor :: proc(t: ^testing.T) {
	g := t_edit_build(t, TRANS_PIXEL)
	testing.expect(t, strings.contains(g, "pow(60\\,1-"), "blocos: 8·60^(1-k)")
	testing.expect(t, strings.count(g, "flags=neighbor") == 2, "A e B voltam ao tamanho em blocos")
	testing.expect(t, strings.contains(g, "scale=1920:1080:flags=neighbor"), "volta ao quadro do clipe")
	testing.expect(t, !strings.contains(g, "boxblur"), "pixelizar não desfoca")
}

@(test)
export_negativo_inverte_perto_do_corte :: proc(t: ^testing.T) {
	g := t_edit_build(t, TRANS_NEGATIVE)
	testing.expect(t, strings.count(g, "negate=enable=") == 2, "A e B invertem perto do corte")
	testing.expect(t, strings.contains(g, "1+0.1500*pow("), "soco de zoom")
	testing.expect(t, strings.contains(g, "*gte(t\\,4.000)"), "corte seco")
}

@(test)
export_estrobo_alterna_a_e_b :: proc(t: ^testing.T) {
	g := t_edit_build(t, TRANS_STROBE)
	testing.expect(t, strings.contains(g, "mod(floor((t-3.800)*12)\\,2)\\,0)"), "A nas fases pares")
	testing.expect(t, strings.contains(g, "mod(floor((t-3.800)*12)\\,2)\\,1)"), "B nas fases ímpares")
	testing.expect(t, strings.contains(g, "gte(t\\,4.200)+lt(t\\,4.200)*"), "B fica depois da janela")
	testing.expect(t, !strings.contains(g, "fade=t=in:st=3.800"), "estrobo não dissolve")
}

@(test)
export_desfoque_dissolve_e_desfoca :: proc(t: ^testing.T) {
	g := t_edit_build(t, TRANS_BLUR)
	testing.expect(t, strings.contains(g, "fade=t=in:st=3.800:d=0.400:alpha=1"), "B entra dissolvendo")
	testing.expect(t, strings.contains(g, "fade=t=out:st=3.800:d=0.400:alpha=1"), "A sai dissolvendo")
	testing.expect(t, strings.contains(g, "boxblur=lr="), "desfocado no meio")
	testing.expect(t, !strings.contains(g, "*gte(t\\,4.000)"), "sem corte seco")
}

@(test)
edit_fx_neutro_longe_do_corte :: proc(t: ^testing.T) {
	for m in TRANS_ZOOM_BLUR ..= TRANS_BLUR {
		e := edit_fx(m, 0)
		testing.expectf(t, e.scl == 1 && e.sx == 1 && e.blur == 0 && e.pix == 0 && !e.neg, "modo %d mexe no quadro com k=0", m)
		testing.expect(t, trans_is_edit(m), "família edit")
	}
	testing.expect(t, edit_k(0) == 0 && edit_k(1) == 0 && edit_k(0.5) == 1, "k: 0 nas pontas, 1 no corte")
	testing.expect(t, edit_fx(TRANS_PIXEL, 1).pix == EDIT_PIX_MIN, "pico = blocos mínimos")
	testing.expect(t, trans_mode_from_panel(22) == TRANS_ZOOM_BLUR && trans_mode_from_panel(27) == TRANS_BLUR, "tiles 22..27")
	testing.expect(t, !edit_strobe_b(3.80, 3.8) && edit_strobe_b(3.80 + 1.5/EDIT_STROBE_HZ, 3.8), "estrobo: A, depois B")
}

// ---------- dissolve orgânico: CUSTO do geq (não só o visual) ----------
// O que travou o capitalismo: geq interpreta a expressão POR PIXEL. Full-res 1080p
// ≈ 2M evals/frame; no clipe inteiro, dezenas de segundos de CPU por transição.
// `enable=between` NÃO basta neste ffmpeg — o filtro ainda avalia. A guarda é:
//   1. DIV >= 8  (1/8 da área = 64× menos pixels; DIV=2 ainda engasgava)
//   2. geq só em luma da miniatura, nunca r=/g=/b= no RGB cheio
//   3. trim no ramo da máscara = só a janela do corte, não o clipe
//   4. alphamerge aplica a miniatura no RGB nítido

@(test)
ghost_mask_div_nao_desce_de_8 :: proc(t: ^testing.T) {
	testing.expectf(t, GHOST_MASK_DIV >= 8,
		"GHOST_MASK_DIV=%d: abaixo de 8 o geq volta a travar o export (capitalismo, 2ª transição)",
		GHOST_MASK_DIV)
}

@(test)
ghost_mask_dims_reduz_cerca_de_64x :: proc(t: ^testing.T) {
	casos := [][2]int{{1920, 1080}, {784, 1168}, {1152, 1712}, {64, 64}, {2, 2}}
	for c in casos {
		mw, mh, ow, oh := ghost_mask_dims(c[0], c[1])
		full := max(c[0], 2) * max(c[1], 2)
		mini := mw * mh
		// piso: pelo menos 16× menos pixels (DIV=8 dá 64×; arredondamento em 2×2 sobra)
		if full >= 64*64 {
			testing.expectf(t, mini * 16 <= full,
				"%dx%d -> miniatura %dx%d (%d px) ainda é gorda demais vs %d",
				c[0], c[1], mw, mh, mini, full)
		}
		testing.expectf(t, ow >= 2 && oh >= 2 && mw >= 2 && mh >= 2,
			"%dx%d: dimensão ímpar/zero na máscara (%d×%d -> %d×%d)", c[0], c[1], mw, mh, ow, oh)
		testing.expectf(t, mw%2 == 0 && mh%2 == 0 && ow%2 == 0 && oh%2 == 0,
			"%dx%d: scale ímpar (%d×%d / %d×%d) — ffmpeg recusa em yuv420", c[0], c[1], mw, mh, ow, oh)
	}
}

// chamada direta: o texto emitido é o contrato. Se alguém "otimizar" de volta p/
// geq RGB + enable=between, este teste quebra sem precisar montar a timeline.
@(test)
ghost_mask_emite_miniatura_trim_e_luma :: proc(t: ^testing.T) {
	fb := strings.builder_make(context.temp_allocator)
	export_ghost_mask(&fb, 31.35, 1.2, false, true, 7, 784, 1168)
	s := strings.to_string(fb)
	mw, mh, ow, oh := ghost_mask_dims(784, 1168)
	want_down := fmt.tprintf("scale=%d:%d:flags=fast_bilinear,format=gray,geq=lum=", mw, mh)
	want_up   := fmt.tprintf("scale=%d:%d:flags=bilinear,format=gray", ow, oh)
	testing.expect(t, strings.contains(s, "trim=31.350:32.550"), "trim = só os 1.2s do corte, não o clipe")
	testing.expect(t, strings.contains(s, want_down), "geq vê a miniatura, não o frame cheio")
	testing.expect(t, strings.contains(s, want_up), "sobe de volta p/ casar com o RGB")
	testing.expect(t, strings.contains(s, "alphamerge"), "máscara aplicada no RGB nítido")
	testing.expect(t, !strings.contains(s, "geq=r="), "geq em RGB = 3 planos × full-res")
	testing.expect(t, !strings.contains(s, "enable="), "enable no geq NÃO pula trabalho neste ffmpeg")
	testing.expect(t, strings.contains(s, "(1-("), "invert=true: o clipe que SAI some nas manchas")
}

@(test)
ghost_mask_persist_ainda_e_miniatura :: proc(t: ^testing.T) {
	fb := strings.builder_make(context.temp_allocator)
	export_ghost_mask(&fb, 0, 1, true, false, 0, 1920, 1080)
	s := strings.to_string(fb)
	mw, mh, _, _ := ghost_mask_dims(1920, 1080)
	want := fmt.tprintf("scale=%d:%d:flags=fast_bilinear,format=gray,geq=lum=", mw, mh)
	testing.expect(t, strings.contains(s, want), "overlay persistente também geq a 1/8 — senão um overlay de 10s trava igual")
	testing.expect(t, !strings.contains(s, "trim="), "persist = máscara o clipe todo (sem janela)")
	testing.expect(t, strings.contains(s, "alphamerge"), "mesmo caminho barato")
}

// O cenário que travou de verdade: clipes longos (16s+7s) e dissolve de 1.2s.
// Sem o trim, o geq rodava nos ~16s do A e nos ~7s do B. Sem a miniatura, 1.2s
// a full-res ainda engasgava. Os dois têm de continuar no grafo montado.
@(test)
dissolve_organico_em_clipe_longo_nao_geq_full :: proc(t: ^testing.T) {
	t_export_reset()
	_ = add_seg(0, 0, 0, 16)
	b := add_seg(1, 16, 0, 7)
	segs[b].trans = 1.2
	segs[b].trans_mode = 1
	testing.expect(t, t_feq(seg_trans(b), 1.2), "dissolve de 1.2s (senão o teste não pega o corte)")
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "trim=15.400:16.600"),
		"máscara recortada na janela do corte (15.4..16.6), não nos 16s do clipe")
	t_assert_geq_barato(t, g, 1920, 1080)
	// nenhum ramo de máscara pode durar o clipe: trim A:B,scale=mini tem B-A ≈ 1.2
	n, ok_all := t_mask_trims_curtos(g, 1.2)
	testing.expect(t, n >= 2, "A (sai) e B (entra) precisam do ramo de máscara")
	testing.expect(t, ok_all, "algum trim da máscara cobriu o clipe inteiro em vez do corte")
}

// cada `geq=` do grafo: luma de miniatura, nunca RGB, nunca full-res, nunca sem alphamerge.
t_assert_geq_barato :: proc(t: ^testing.T, g: string, fw, fh: int) {
	testing.expect(t, !strings.contains(g, "geq=r="), "geq=r= avalia RGB cheio — o que travou o export")
	testing.expect(t, !strings.contains(g, "geq=g="), "geq=g= idem")
	testing.expect(t, !strings.contains(g, "geq=b="), "geq=b= idem")
	nge := strings.count(g, "geq=")
	nlum := strings.count(g, "format=gray,geq=lum=")
	testing.expectf(t, nge == nlum && nge > 0,
		"%d geq= mas só %d em luma cinza — o resto é o caminho lento", nge, nlum)
	testing.expect(t, strings.count(g, "alphamerge") == nge,
		"cada geq precisa de alphamerge no RGB cheio")
	// scale=W:H imediatamente antes do geq de luma
	needle := "scale="
	from := 0
	for {
		i := strings.index(g[from:], "format=gray,geq=lum=")
		if i < 0 do break
		at := from + i
		// recua até o scale= mais próximo à esquerda
		chunk := g[:at]
		ls := strings.last_index(chunk, needle)
		testing.expect(t, ls >= 0, "geq=lum sem scale= antes")
		if ls < 0 do break
		rest := g[ls+len(needle):]
		w, n1, ok1 := t_num_head(rest)
		if !ok1 || n1 >= len(rest) || rest[n1] != ':' {
			testing.expect(t, false, "não li W do scale antes do geq")
			break
		}
		h, _, ok2 := t_num_head(rest[n1+1:])
		testing.expect(t, ok2, "não li H do scale antes do geq")
		area := int(w) * int(h)
		full := fw * fh
		testing.expectf(t, area * 16 <= full,
			"geq a %dx%d (%d px) ainda é gordo vs canvas %dx%d — DIV caiu?",
			int(w), int(h), area, fw, fh)
		from = at + 1
	}
}

// trims do ramo da máscara: `trim=A:B,scale=` (o trim de vídeo é `]trim=` sem scale na cola).
t_mask_trims_curtos :: proc(g: string, want_d: f32) -> (n: int, all_short: bool) {
	all_short = true
	from := 0
	for {
		i := strings.index(g[from:], "trim=")
		if i < 0 do break
		at := from + i
		rest := g[at+5:]
		a, n1, ok1 := t_num_head(rest)
		if !ok1 || n1 >= len(rest) || rest[n1] != ':' {
			from = at + 5
			continue
		}
		b, n2, ok2 := t_num_head(rest[n1+1:])
		if !ok2 {
			from = at + 5
			continue
		}
		after := rest[n1+1+n2:]
		if !strings.has_prefix(after, ",scale=") {
			from = at + 5
			continue
		}
		n += 1
		d := b - a
		if d < want_d-0.05 || d > want_d+0.05 do all_short = false
		from = at + 5
	}
	return
}

// Clipe opaco, sem giro/fade/dissolver: caminho DIRETO (sem canvas preto + overlay).
// O overlay em 1080p30 na duração inteira era o maior custo do recorte simples.
@(test)
export_clipe_simples_nao_usa_rgba :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "format=yuv420p"), "recorte simples em yuv420p")
	testing.expect(t, !strings.contains(g, "format=rgba"), "rgba no clipe opaco é custo à toa")
	testing.expect(t, !strings.contains(g, "overlay="), "recorte simples não precisa de overlay")
	testing.expect(t, !strings.contains(g, "color=c=black"), "sem canvas preto na duração inteira")
}

@(test)
export_cortes_fracionarios_seguem_audio :: proc(t: ^testing.T) {
	t_export_reset()
	for i in 0 ..< 20 do add_seg(0, f32(i)*0.315, 0, 0.315)
	_, g := t_build(t)
	// 6,3 s a 30 fps = 189 quadros. Arredondar cada corte daria só 180.
	testing.expect(t, strings.count(g, "trim=end_frame=9[p") == 11)
	testing.expect(t, strings.count(g, "trim=end_frame=10[p") == 9)
	testing.expect(t, strings.contains(g, "concat=n=20:v=1:a=0,settb=1/30,setpts=N"))
	testing.expect(t, strings.contains(g, "adelay=5985:all=1"))
}

@(test)
export_vao_curto_cruza_limite_de_quadro :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 1.01)
	add_seg(1, 1.025, 0, 1)
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "r=30,trim=end_frame=1,format=yuv420p,setsar=1[p1]"))
	testing.expect(t, strings.contains(g, "concat=n=3:v=1:a=0"))
}

@(test)
export_cortes_sequenciais_usam_concat :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	add_seg(1, 10, 0, 8)
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "concat=n=2:v=1:a=0"), "dois cortes em sequência: concat, não overlay")
	testing.expect(t, !strings.contains(g, "overlay="), "sem sobreposição não tem overlay")
	testing.expect(t, strings.count(g, "setsar=1") >= 2, "concat exige SAR idêntico — JPEG com 2877:2876 vs scale 1380960:1379761 quebrava")
}

// Canvas Custom 640x1280 + fonte 720x1280: o concat morria se o scale fosse
// pulado (probe == box) e o decode real viesse 720. Sempre scale+pad no canvas.
@(test)
export_concat_encaixa_fonte_diferente_do_canvas :: proc(t: ^testing.T) {
	t_export_reset()
	clips[0].vw = 720; clips[0].vh = 1280
	clips[1].vw = 720; clips[1].vh = 1280
	proj_w = 640; proj_h = 1280
	add_seg(0, 0, 0, 10)
	add_seg(1, 10, 0, 8)
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "concat=n=2:v=1:a=0"), "cortes em sequência ainda usam concat")
	testing.expect(t, strings.contains(g, "force_original_aspect_ratio=decrease"), "scale não estica; letterbox")
	testing.expect(t, strings.contains(g, "scale=640:1280"), "encaixa no canvas, não no box da fonte")
	testing.expect(t, strings.contains(g, "pad=640:1280"), "todo pedaço termina no canvas")
	testing.expect(t, strings.count(g, "pad=640:1280") >= 2, "os dois clipes padam, não só um")
}

// Slideshow de JPEG: NÃO usar `-loop 1 -t DUR` no demuxer (redecodifica 30×/s em
// todos os inputs ao mesmo tempo → CPU 100%, GPU do NVENC parada). Decode 1×,
// scale 1×, `loop` no filtro.
@(test)
export_fotos_clonam_depois_do_scale :: proc(t: ^testing.T) {
	t_export_reset()
	clips[0].is_img = true
	clips[0].src_audio = false
	clips[0].path = "foto.jpg"
	clips[0].vw = 4000; clips[0].vh = 5333 // maior que o canvas: tem de scale 1×
	proj_w = 1440; proj_h = 1918
	add_seg(0, 0, 0, 3)
	args, g := t_build(t)
	testing.expect(t, !t_has(args, "-loop"), "demuxer -loop 1 em JPEG redecodificava o arquivo o tempo todo")
	testing.expect(t, t_has(args, "-framerate"), "imagem ainda declara 30fps no input (1 frame)")
	testing.expect(t, strings.contains(g, "loop=-1:size=1"), "duração da foto vem do filtro loop, depois do scale")
	testing.expect(t, strings.contains(g, "setsar=1"), "SAR normalizado p/ o concat")
	// o scale do CLIPE (não o da prévia 480×270 no fim) tem de VIR ANTES do loop
	clip := g
	if s := strings.index(g, "split=2"); s >= 0 do clip = g[:s]
	i_scale := strings.index(clip, ",scale=")
	i_loop := strings.index(clip, "loop=-1:size=1")
	testing.expect(t, i_scale >= 0 && i_loop >= 0 && i_scale < i_loop, "scale antes do loop: 1 scale por foto, não 30/s")
}

@(test)
export_err_nvenc_so_quando_e_a_placa :: proc(t: ^testing.T) {
	testing.expect(t, export_err_is_nvenc("[h264_nvenc @ 1] OpenEncodeSessionEx failed"), "falha do encoder")
	testing.expect(t, export_err_is_nvenc("Cannot load nvcuda.dll"), "sem CUDA")
	testing.expect(t, !export_err_is_nvenc("[Parsed_concat_257] Input link in0:v0 parameters do not match"),
		"SAR/concat não é a GPU — não desligar NVENC")
	testing.expect(t, !export_err_is_nvenc("No such filter: 'fifo'"), "filtro ausente não é a GPU")
}

@(test)
export_pip_continua_com_overlay :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	add_seg(1, 0, 0, 10, 1) // mesma janela, trilha de cima = PiP/compose
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "overlay="), "clipes sobrepostos ainda passam pelo overlay")
	testing.expect(t, strings.contains(g, "color=c=black"), "compose usa o canvas")
}

@(test)
export_gpu_nao_forca_cuvid_no_input :: proc(t: ^testing.T) {
	t_export_reset()
	clips[0].vcodec = "h264"
	add_seg(0, 0, 0, 10)
	args, _, ok := export_build_args("saida.mp4", true, true)
	testing.expect(t, ok, "montagem GPU recusada")
	testing.expect(t, !t_has(args, "h264_cuvid"), "cuvid no input derrubava o NVENC (fallback CPU) quando a sessão NVDEC recusava")
}

@(test)
export_opacidade_continua_em_rgba :: proc(t: ^testing.T) {
	t_export_reset()
	si := add_seg(0, 0, 0, 10)
	segs[si].opacity = 0.5
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "format=rgba"), "opacidade < 1 precisa de alpha no overlay")
}

// Presets de VELOCIDADE (não confundir com CRF): Baixa tem de sair mais rápida que Média,
// senão o botão só muda o tamanho do arquivo e o usuário acha que "não tem como acelerar".
@(test)
export_baixa_usa_preset_rapido_na_cpu :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	export_qual = .Low
	args, _ := t_build(t)
	p, ok := t_arg_after(args, "-preset")
	testing.expect(t, ok && p == "ultrafast", "Baixa em CPU: ultrafast")
	export_qual = .Medium
	args, _ = t_build(t)
	p, ok = t_arg_after(args, "-preset")
	testing.expect(t, ok && p == "ultrafast", "Média em CPU: ultrafast")
}

@(test)
export_gpu_media_nao_fica_em_p5 :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	args, _, ok := export_build_args("saida.mp4", true, true)
	testing.expect(t, ok, "montagem GPU recusada")
	p, has := t_arg_after(args, "-preset")
	testing.expect(t, has && p == "p1", "Média em NVENC: p1")
	export_qual = .Low
	args, _, ok = export_build_args("saida.mp4", true, true)
	testing.expect(t, ok, "montagem GPU Baixa recusada")
	p, has = t_arg_after(args, "-preset")
	testing.expect(t, has && p == "p1", "Baixa em NVENC: p1")
}

@(test)
export_webm_usa_cpu_used :: proc(t: ^testing.T) {
	t_export_reset()
	export_fmt = .WEBM
	add_seg(0, 0, 0, 10)
	args, _ := t_build(t)
	v, ok := t_arg_after(args, "-cpu-used")
	testing.expect(t, ok && v == "5", "WEBM Média sem -cpu-used (default 1) é o export mais lento")
	export_fmt = .MP4
}

// Prévia ao vivo é obrigatória. Este ffmpeg não tem `fifo` — o grafo NÃO pode usá-lo.
@(test)
export_previa_sempre_emite_vpout :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 10)
	args, g := t_build(t)
	testing.expect(t, strings.contains(g, "vpout"), "prévia sempre tem ramo vpout")
	testing.expect(t, strings.contains(g, "split=2"), "prévia sai de um split")
	testing.expect(t, !strings.contains(g, "fifo"), "este ffmpeg não tem o filtro fifo — export morria")
	testing.expect(t, t_has(args, "pipe:1"), "prévia sai em pipe:1")
}

// efeitos de faixa NOVOS: filtros baratos (sem geq RGB, que travava o export).
// O clipe de efeito vive numa trilha ACIMA do vídeo (exclusivo no espaço).
@(test)
export_fx_novos_usam_filtros_baratos :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 20, 0)
	kinds := []int{ FX_PIXEL, FX_BLUR, FX_GRAIN, FX_MIRROR, FX_SHARP, FX_SPOT, FX_SHAKE, FX_POSTER, FX_INVERT, FX_WAVE, FX_HUE, FX_GLOW, FX_KALEIDO, FX_SCAN, FX_EDGE, FX_BLUR_PART }
	nfx = len(kinds)
	for k, i in kinds {
		fxsegs[i] = FxSeg{ kind = k, track = 1, start = f32(i) * 2, dur = 1.5, amount = 0.5, radius = 0.4, speed = 8 }
	}
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "flags=neighbor"), "pixelizar = scale neighbor")
	testing.expect(t, strings.contains(g, "boxblur="), "desfoque")
	testing.expect(t, strings.contains(g, "overlay="), "desfoque local cola a região")
	testing.expect(t, strings.contains(g, "noise=alls="), "granulação")
	testing.expect(t, strings.contains(g, "hstack"), "espelhar horizontal")
	testing.expect(t, strings.contains(g, "unsharp="), "nitidez")
	testing.expect(t, strings.contains(g, "vignette=angle="), "holofote")
	testing.expect(t, strings.contains(g, "sin(2*PI*t"), "tremor")
	testing.expect(t, strings.contains(g, "lutrgb="), "posterizar")
	testing.expect(t, strings.contains(g, "negate"), "inverter")
	testing.expect(t, strings.contains(g, "hue=h="), "matiz")
	testing.expect(t, strings.contains(g, "blend=all_mode=screen"), "brilho")
	testing.expect(t, strings.contains(g, "edgedetect="), "contorno")
	testing.expect(t, !strings.contains(g, "geq=r="), "efeitos novos não usam geq RGB")
}

@(test)
export_fx_desfoque_local_crop_overlay :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 6, 0)
	nfx = 1
	fxsegs[0] = FxSeg{ kind = FX_BLUR_PART, track = 1, start = 0, dur = 3, amount = 0.6, radius = 0.25, cx = 0.1, cy = -0.1 }
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "bpA0"), "split da região")
	testing.expect(t, strings.contains(g, "boxblur="), "desfoca o recorte")
	testing.expect(t, strings.contains(g, "crop="), "recorta a parte")
	testing.expect(t, !strings.contains(g, "geq=r="), "sem geq RGB")
}

@(test)
export_fx_desfoque_local_circulo_usa_mascara :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 6, 0)
	nfx = 1
	fxsegs[0] = FxSeg{ kind = FX_BLUR_PART, track = 1, start = 0, dur = 3, amount = 0.6, radius = 0.25, angle = 0.5 }
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "geq=lum="), "círculo = máscara luma")
	testing.expect(t, strings.contains(g, "alphamerge"), "cola com alpha")
	testing.expect(t, !strings.contains(g, "geq=r="), "sem geq RGB")
}

@(test)
export_fx_espelhar_vertical_usa_vstack :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 6, 0)
	nfx = 1
	fxsegs[0] = FxSeg{ kind = FX_MIRROR, track = 1, start = 0, dur = 3, amount = 1, angle = 0.5 }
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "vstack"), "espelhar vertical")
	testing.expect(t, strings.contains(g, "vflip"), "metade de baixo é a de cima invertida")
	testing.expect(t, !strings.contains(g, "hstack"), "não mistura com o horizontal")
}

// chroma key: efeito numa trilha ACIMA do green screen; keya só o topmost (não o fundo).
@(test)
export_fx_chroma_key_no_segmento :: proc(t: ^testing.T) {
	t_export_reset()
	g_nv = 3
	add_seg(0, 0, 0, 6, 0) // fundo V1
	add_seg(1, 0, 0, 6, 1) // green screen V2
	nfx = 1
	// chroma na V3 (acima) — não pode sobrepor o clipe na mesma trilha
	fxsegs[0] = FxSeg{ kind = FX_CHROMA, track = 2, start = 0, dur = 6, amount = 0.4, radius = 0.2, angle = 0 }
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "chromakey=0x00FF00"), "key verde no grafo")
	testing.expect(t, strings.contains(g, ":1"), "yuv=1 no chromakey")
	testing.expect(t, !strings.contains(g, "chromakey=0x0000FF"), "não é azul")
	testing.expect(t, !strings.contains(g, "fxb0"), "chroma não vai no composto da faixa")
}

@(test)
export_fx_chroma_keya_so_o_topmost :: proc(t: ^testing.T) {
	t_export_reset()
	g_nv = 3
	add_seg(0, 0, 0, 6, 0) // fundo — NÃO deve receber chromakey
	add_seg(1, 0, 0, 6, 1) // green screen — deve receber
	nfx = 1
	fxsegs[0] = FxSeg{ kind = FX_CHROMA, track = 2, start = 0, dur = 6, amount = 0.5, radius = 0.25, angle = 0 }
	ck0, ok0 := export_chroma_for_seg(0)
	ck1, ok1 := export_chroma_for_seg(1)
	_ = ck0
	testing.expect(t, !ok0, "fundo (trilha mais baixa) não é keyado")
	testing.expect(t, ok1 && ck1.kind == FX_CHROMA, "green screen (topmost sob o efeito) é keyado")
}

@(test)
export_fx_chroma_azul :: proc(t: ^testing.T) {
	t_export_reset()
	g_nv = 2
	add_seg(0, 0, 0, 6, 0) // blue screen na V1
	nfx = 1
	fxsegs[0] = FxSeg{ kind = FX_CHROMA, track = 1, start = 0, dur = 6, amount = 0.5, radius = 0.25, angle = 0.5 }
	_, g := t_build(t)
	testing.expect(t, strings.contains(g, "chromakey=0x0000FF"), "key azul")
}

@(test)
export_desfoque_forte_acompanha_resolucao :: proc(t: ^testing.T) {
    for kind in ([]int{FX_BLUR, FX_BLUR_PART}) {
        for angle in ([]f32{0, 1}) {
            b: strings.Builder
            export_emit_track_fx(&b, FxSeg{kind = kind, amount = 1, angle = angle}, 0, 1920, 1080)
            testing.expect(t, strings.contains(strings.to_string(b), "boxblur=lr=108.0:lp=3:cr=54.0:cp=3"), "raio forte em Full HD, com tres passadas")
            strings.builder_destroy(&b)
            export_emit_track_fx(&b, FxSeg{kind = kind, amount = 1, angle = angle}, 0, 3840, 2160)
            testing.expect(t, strings.contains(strings.to_string(b), "boxblur=lr=216.0:lp=3:cr=108.0:cp=3"), "4K preserva a intensidade relativa")
            strings.builder_destroy(&b)
        }
    }
}

@(test)
canvas_blur_export :: proc(t: ^testing.T) {
    t_export_reset()
    defer canvas_blur = false
    defer set_proj_res(1920, 1080)
    canvas_blur = true
    a := add_seg(0, 0, 0, 5)
    set_proj_res(1080, 1920)
    testing.expect(t, canvas_base_seg(a))
    _, g := t_build(t)
    testing.expect(t, strings.contains(g, "force_original_aspect_ratio=increase,crop=1080:1920"))
    testing.expect(t, strings.contains(g, "gblur=sigma=59.400:steps=3"))
    testing.expect(t, strings.contains(g, "[cbfg0]null[v0]"))
    testing.expect(t, strings.contains(save_project_text(), "canvas_blur 1"))
    b := add_seg(1, 0, 0, 5)
    segs[b].track = segs[a].track + 1
    testing.expect(t, !canvas_base_seg(b), "overlays must not cover the base with another background")
    canvas_blur = false
    _, plain := t_build(t)
    testing.expect(t, !strings.contains(plain, "[cbblur"))
}

@(test)
canvas_blur_strength_persists_and_scales :: proc(t: ^testing.T) {
    t_export_reset()
    defer canvas_blur = false
    defer canvas_blur_amount = 0.5
    defer set_proj_res(1920, 1080)
    _ = add_seg(0, 0, 0, 2)
    canvas_blur = true
    set_proj_res(1080, 1920)
    for amount in ([]f32{0, 0.25, 0.5, 1}) {
        canvas_blur_amount = amount
        _, graph := t_build(t)
        expected := fmt.tprintf("gblur=sigma=%.3f:steps=3", 118.8*amount)
        testing.expect(t, strings.contains(graph, expected), "export must use the selected strength")
        saved := save_project_text()
        for line in strings.split_lines(saved, context.temp_allocator) {
            if !strings.has_prefix(line, "canvas_blur ") do continue
            enabled, restored := canvas_blur_parse(strings.fields(line, context.temp_allocator))
            testing.expect(t, enabled && abs(restored-amount) < 0.00001, "save/load round trip")
        }
    }
    _, legacy := canvas_blur_parse([]string{"canvas_blur", "1"})
    testing.expect(t, legacy == 0.5, "old projects keep their previous appearance")
    for invalid in ([]string{"NaN", "-1", "2", "invalid"}) {
        _, strength := canvas_blur_parse([]string{"canvas_blur", "1", invalid})
        testing.expect(t, strength == 0.5, "invalid strength falls back safely")
    }
    set_proj_res(2160, 3840)
    _, graph4k := t_build(t)
    testing.expect(t, strings.contains(graph4k, "gblur=sigma=237.600:steps=3"), "4K keeps relative strength")
}

@(test)
export_fx_intervalo_inclusivo :: proc(t: ^testing.T) {
	t_export_reset()
	add_seg(0, 0, 0, 5, 0)
	nfx = 1
	fxsegs[0] = FxSeg{kind = FX_BLUR_PART, track = 1, start = 1.125, dur = 0.75, amount = 0.5, angle = 1}
	_, graph := t_build(t)
	gate :: "enable='between(t\\,1.125\\,1.875)'"
	testing.expect(t, strings.contains(graph, "cp=3:" + gate), "limitar boxblur")
	testing.expect(t, strings.contains(graph, "':" + gate + ",scale="), "limitar mascara")
	testing.expect(t, strings.contains(graph, "overlay=0:0:" + gate + ":eof_action=pass"), "mesmo intervalo no overlay")
	for kind in ([]int{FX_GRAIN, FX_SPOT}) {
		b: strings.Builder
		e := fxsegs[0]
		e.kind = kind
		export_emit_track_fx(&b, e, 0, 320, 180)
		testing.expect(t, !strings.contains(strings.to_string(b), "enable="), "preservar estado do filtro")
		strings.builder_destroy(&b)
	}
}
