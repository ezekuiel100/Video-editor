package main

import rl "vendor:raylib"
import "base:intrinsics"
import "core:fmt"
import "core:math"

State :: struct {
	active_tab: int,
	playing:    bool,
	playhead:   f32, // segundos, tempo absoluto na timeline
	zoom:       f32, // pixels por segundo = 20 * zoom
	drag:       Drag,
}
Drag :: enum { None, Playhead, Clip, Bin, FadeIn, FadeOut, Vol, PreviewMove, Trans, TransDur, FxCenter, FxLib, FxClip, FxTrim, FxCtr, Keyframe }
trans_drag: int = -1 // tipo de transição sendo arrastado do painel (-1 = nenhum)
sel_trans: int = -1  // transição/fade SELECIONADO na timeline = índice do seg (-1 = nenhum)
sel_trans_kind: int = 0 // 0=transição de corte | 1=fade entrada | 2=fade saída | 3=overlay orgânico
trans_panel_scroll: f32 // rolagem da aba Transições (tiles extra)
fx_panel_scroll:    f32 // rolagem da aba Efeitos (tiles extra)
VOL_MAX :: f32(2) // teto do volume por segmento (200%) — usado na linha de volume e sliders
st: State

// Um segmento é uma COLOCAÇÃO na timeline: aponta para uma mídia-fonte (clips[])
// e recorta um trecho dela (in_off..in_off+dur). Vários segmentos podem apontar
// para a mesma fonte — é isso que permite cortar/dividir um clipe sem duplicar
// decode, áudio ou textura (tudo continua na fonte).
SEG_MOTION_MAX :: MOTION_MAX

Seg :: struct {
    anim: Animation,
    cutout: Cutout,
    mask: ClipMask, // local clip alpha mask, inherited by copies and history

    motion_n: int,
    motion: [SEG_MOTION_MAX]MotionKey, // displacement relative to px/py
    motion_offset: f32, // trim/split time offset

	src:    int, // índice da mídia-fonte em clips[]
	track:  int, // trilha (0 = base/V1 embaixo; maior = por cima — vence no preview)
	start:  f32, // tempo na timeline onde o segmento começa (s)
	in_off: f32, // deslocamento dentro da fonte (s) — ponto de entrada
	dur:    f32, // duração do segmento (s)
	// controles de áudio por segmento (aplicados no stream ativo via SetMusicVolume)
	vol:      f32,  // multiplicador de volume (1 = 100%); 0 no zero-value tratado como 1
	muted:    bool, // silencia este segmento
	fade_in:  f32,  // duração do fade-in de áudio (s)
	fade_out: f32,  // duração do fade-out de áudio (s)
	// transform de vídeo (compositing das trilhas): PiP, split-screen, etc.
	scale:    f32,  // escala (1 = 100%); 0 no zero-value tratado como 1
	px, py:   f32,  // posição: fração do frame a partir do centro (0,0 = centro)
	rot:      f32,  // rotação (graus)
	opacity:  f32,  // opacidade (0 = transparente, 1 = opaco)
	// velocidade de reprodução: dur é SEMPRE tempo de timeline; a fonte consumida é
	// dur*speed (a partir de in_off). speed 2 = 2x (mais rápido); 0.5 = câmera lenta.
	speed:    f32,  // 1 = normal; 0 no zero-value tratado como 1
	// TRANSIÇÃO no corte com o clipe anterior adjacente na mesma trilha.
	// `trans` = duração em segundos, CENTRADA no corte (metade em cada clipe). 0 = sem.
	// trans_mode (salvo no .ovp):
	//   0 dissolver | 1 orgânico (tinta) | 2..5 wipe L/R/U/D | 6..9 deslizar L/R/U/D
	//   10 íris | 11 flash | 12 zoom
	trans:      f32,
	trans_mode: int,
	// FADE PRETO: o clipe surge do preto nos primeiros `vfin` s e some no preto nos
	// últimos `vfout` s (rampa de opacidade; na trilha base = preto de verdade).
	vfin:     f32,
	vfout:    f32,
	// RECORTE ESPACIAL (crop): sub-região do quadro a MANTER, em frações [0,1] da fonte
	// (crop_w<=0 no zero-value = quadro inteiro, sem recorte). A região recortada é ajustada
	// ao canvas preservando o aspecto dela; escala/posição/rotação atuam por cima.
	crop_x, crop_y, crop_w, crop_h: f32,
	// ZOOM ANIMADO (Pan & Zoom estilo NLE): quando zoom_anim=true, a REGIÃO de recorte
	// vai de (crop_*) no INÍCIO do clipe a (crop2_*) no FIM, interpolada no tempo com easing
	// suave. Reaproveita TODO o render/escala do crop (a região menor = mais zoom). Preview
	// anima ao vivo (GPU bilinear, coords float). No export vira `zoompan` com a MESMA
	// curva + upsample (2× vídeo / 4× imagem) e downsample lanczos 2× (o filtro arredonda
	// x/y p/ int e amostra nearest — sem o downsample o arquivo treme; ver start_export).
	// crop não serve lá: fixa w/h na init.
	// zoom_anim=false = recorte estático.
	zoom_anim: bool,
	crop2_x, crop2_y, crop2_w, crop2_h: f32,
	// EFEITO de distorção radial (bulge/pinch): infla o rosto/centro (bulge>0) ou aperta
	// (bulge<0). bulge=0 no zero-value = efeito DESLIGADO. Centro do efeito = (0.5+bulge_x,
	// 0.5+bulge_y) em coords LOCAIS da região exibida (bulge_x/y = deslocamento do meio).
	// bulge_r = raio [0..1]; 0 no zero-value tratado como BULGE_R_DEF. Aplicado por um
	// fragment shader no preview (ao vivo); no export, por `remap` com mapas xmap/ymap
	// gerados em PGM 16 bits (write_bulge_maps) e passados como inputs — ver start_export.
	bulge:   f32,
	bulge_x: f32,
	bulge_y: f32,
	bulge_r: f32,
	// WOBBLE: anima a distorção — a força efetiva oscila `bulge ± wobble` por uma senoide
	// no tempo LOCAL do segmento (playhead-start). wobble=0 = estático. wobble_speed em Hz
	// (0 no zero-value tratado como WOBBLE_HZ_DEF). Preview passa a força já modulada ao
	// shader; export gera 1 período de mapas e faz o remap ciclar (ver start_export).
	wobble:       f32,
	wobble_speed: f32,
	// SÓ-ÁUDIO: segmento de trilha de áudio criado por "Separar áudio" — a fonte é um
	// VÍDEO, mas este segmento toca apenas o áudio dela (o preview/export ignoram o
	// vídeo dele). Falso no zero-value = comportamento normal pela mídia.
	aonly: bool,
	// EFEITOS DE COR: aplicados no MESMO fragment shader do bulge (preview ao vivo) e
	// mapeados p/ filtros do ffmpeg no export (eq/hue/negate/colorchannelmixer/vignette).
	// TODOS os campos têm 0 = NEUTRO (zero-value = sem efeito; projetos antigos abrem iguais).
	fx_bright:   f32, // brilho    -1..1 (0 neutro; somado)
	fx_contrast: f32, // contraste -1..1 (0 neutro; efetivo = 1+valor, em torno de 0.5)
	fx_satur:    f32, // saturação -1..1 (0 neutro; efetivo = 1+valor)
	fx_look:     f32, // visual: 0 nenhum | 1 P&B | 2 sépia | 3 inverter
	fx_vignette: f32, // vinheta 0..1 (escurece as bordas)
	fx_temp:     f32, // temperatura -1(frio)..1(quente): +R/-B quente, -R/+B frio
}

// modos de transição no CORTE (campo trans_mode). Fades preto são vfin/vfout, à parte.
TRANS_DISSOLVE :: 0
TRANS_GHOST    :: 1
TRANS_WIPE_L   :: 2
TRANS_WIPE_R   :: 3
TRANS_WIPE_U   :: 4
TRANS_WIPE_D   :: 5
TRANS_SLIDE_L  :: 6
TRANS_SLIDE_R  :: 7
TRANS_SLIDE_U  :: 8
TRANS_SLIDE_D  :: 9
TRANS_IRIS     :: 10
TRANS_FLASH    :: 11
TRANS_ZOOM     :: 12
TRANS_SPIN     :: 13 // giro 360° (CapCut / TikTok)
TRANS_WHIP     :: 14 // whip pan rápido
TRANS_GLITCH   :: 15 // glitch RGB
TRANS_FLIP     :: 16 // flip horizontal (vira a página)
TRANS_ZOOM_OUT :: 17 // zoom inverso (afasta)
TRANS_CLOCK    :: 18 // wipe de relógio
TRANS_SHAKE    :: 19 // tremor no corte
// transições de EDIT (TikTok/CapCut): a intensidade `k` sobe até o corte e desce depois
TRANS_ZOOM_BLUR :: 20 // zoom punch com desfoque, corte seco
TRANS_STRETCH   :: 21 // estica na horizontal, corte seco
TRANS_PIXEL     :: 22 // pixeliza até o corte e volta
TRANS_NEGATIVE  :: 23 // flash negativo + soco de zoom
TRANS_STROBE    :: 24 // pisca A/B
TRANS_BLUR      :: 25 // desfoque cruzado (dissolver borrado)

// tile do painel: 0 dissolver | 1 fade in | 2 fade out | 3 orgânico | 4+ = TRANS_* + 2
trans_panel_is_cut :: proc(kind: int) -> bool { return kind == 0 || kind == 3 || kind >= 4 }
trans_mode_from_panel :: proc(kind: int) -> int {
	switch kind {
	case 0: return TRANS_DISSOLVE
	case 3: return TRANS_GHOST
	}
	if kind >= 4 do return kind - 2
	return TRANS_DISSOLVE
}
trans_is_mask :: proc(m: int) -> bool {
	return m == TRANS_GHOST || (m >= TRANS_WIPE_L && m <= TRANS_WIPE_D) || m == TRANS_IRIS || m == TRANS_CLOCK
}
trans_is_slide :: proc(m: int) -> bool { return (m >= TRANS_SLIDE_L && m <= TRANS_SLIDE_D) || m == TRANS_WHIP }
trans_is_dissolve :: proc(m: int) -> bool { return m == TRANS_DISSOLVE }
trans_tiktok_fast :: proc(m: int) -> bool {
	return m == TRANS_WHIP || m == TRANS_GLITCH || m == TRANS_SHAKE || m == TRANS_SPIN || m == TRANS_FLIP
}
// duração ao aplicar: as de edit são rápidas (o impacto está no corte)
trans_default_dur :: proc(m: int) -> f32 {
	switch m {
	case TRANS_GHOST:    return 1.2
	case TRANS_NEGATIVE: return 0.3
	case TRANS_ZOOM_BLUR, TRANS_STRETCH: return 0.4
	case TRANS_PIXEL, TRANS_STROBE:      return 0.5
	case TRANS_BLUR:     return 0.6
	}
	return trans_tiktok_fast(m) ? 0.4 : 1
}
trans_slide_dir :: proc(m: int) -> (dx, dy: f32) {
	switch m {
	case TRANS_SLIDE_L: return -1, 0
	case TRANS_SLIDE_R: return  1, 0
	case TRANS_SLIDE_U: return  0, -1
	case TRANS_SLIDE_D: return  0,  1
	case TRANS_WHIP:    return -1.25, 0 // overshoot: o whip “passa” do quadro
	}
	return 0, 0
}
trans_mode_name :: proc(m: int) -> cstring {
	switch m {
	case TRANS_DISSOLVE: return "Dissolver"
	case TRANS_GHOST:    return "Dissolve orgânico"
	case TRANS_WIPE_L:   return "Wipe esquerda"
	case TRANS_WIPE_R:   return "Wipe direita"
	case TRANS_WIPE_U:   return "Wipe cima"
	case TRANS_WIPE_D:   return "Wipe baixo"
	case TRANS_SLIDE_L:  return "Deslizar esquerda"
	case TRANS_SLIDE_R:  return "Deslizar direita"
	case TRANS_SLIDE_U:  return "Deslizar cima"
	case TRANS_SLIDE_D:  return "Deslizar baixo"
	case TRANS_IRIS:     return "Íris"
	case TRANS_FLASH:    return "Flash"
	case TRANS_ZOOM:     return "Zoom"
	case TRANS_SPIN:     return "Giro"
	case TRANS_WHIP:     return "Whip"
	case TRANS_GLITCH:   return "Glitch"
	case TRANS_FLIP:     return "Flip"
	case TRANS_ZOOM_OUT: return "Zoom out"
	case TRANS_CLOCK:    return "Relógio"
	case TRANS_SHAKE:    return "Tremor"
	case TRANS_ZOOM_BLUR: return "Zoom punch"
	case TRANS_STRETCH:  return "Esticar"
	case TRANS_PIXEL:    return "Pixelizar"
	case TRANS_NEGATIVE: return "Negativo"
	case TRANS_STROBE:   return "Estrobo"
	case TRANS_BLUR:     return "Desfoque"
	}
	return "Transição"
}

// ---- transições de EDIT: a MESMA conta roda na prévia (shader) e no export (ffmpeg) ----
EDIT_BLUR_MAX   :: f32(0.03) // raio máx. do desfoque, fração da LARGURA do clipe
EDIT_BLUR_STEPS :: 5         // o export não anima o raio do boxblur: vai em degraus (enable)
EDIT_PIX_MIN    :: f32(8)    // blocos na largura no pico do pixelizar
EDIT_PIX_RATIO  :: f32(60)   // longe do corte: 8*60 = 480 blocos (quase nítido)
EDIT_STROBE_HZ  :: f32(12)   // trocas A/B por segundo no estrobo

trans_is_edit :: proc(m: int) -> bool { return m >= TRANS_ZOOM_BLUR && m <= TRANS_BLUR }
// corte SECO no meio da janela: A só antes do corte, B só depois
trans_hard_cut :: proc(m: int) -> bool {
	return m == TRANS_ZOOM_BLUR || m == TRANS_STRETCH || m == TRANS_PIXEL || m == TRANS_NEGATIVE
}
// intensidade da transição de edit em p (0..1 da janela): 0 nas pontas, 1 no corte
edit_k :: proc(p: f32) -> f32 { return 1 - abs(2*clamp(p, 0, 1) - 1) }

// o que a transição de edit faz com UM clipe na intensidade k. pix = blocos na largura (0 = off).
EditFx :: struct { scl, sx, blur, pix: f32, neg: bool }
edit_fx :: proc(mode: int, k: f32) -> EditFx {
	k2 := k*k
	fx := EditFx{ scl = 1, sx = 1 }
	switch mode {
	case TRANS_ZOOM_BLUR: fx.scl = 1 + 0.7*k2; fx.blur = edit_blur_q(k2)
	case TRANS_STRETCH:   fx.sx = 1 + 2.2*k2;  fx.blur = edit_blur_q(0.6*k2)
	case TRANS_PIXEL:     if k > 0 do fx.pix = math.floor(EDIT_PIX_MIN*math.pow(EDIT_PIX_RATIO, 1-k) + 0.5)
	case TRANS_NEGATIVE:  fx.scl = 1 + 0.15*k2; fx.neg = k > 0.35
	case TRANS_BLUR:      fx.blur = edit_blur_q(k)
	}
	return fx
}
// desfoque 0..1 em degraus (EDIT_BLUR_STEPS): o export emite um boxblur por degrau
edit_blur_q :: proc(b: f32) -> f32 {
	return math.floor(clamp(b, 0, 1)*EDIT_BLUR_STEPS + 0.5) / EDIT_BLUR_STEPS
}
// trecho da janela (em p) em que o clipe aparece e recebe o efeito
edit_role_span :: proc(mode: int, incoming: bool) -> (lo, hi: f32) {
	if trans_hard_cut(mode) do return incoming ? 0.5 : 0, incoming ? 1 : 0.5
	return 0, 1
}
// estrobo: A nas fases pares, B nas ímpares (fase = trocas desde o início da janela)
edit_strobe_b :: proc(t, t0: f32) -> bool {
	return int(math.floor((t - t0)*EDIT_STROBE_HZ)) %% 2 == 1
}
trans_panel_name :: proc(kind: int) -> cstring {
	switch kind {
	case 1: return "Fade de entrada"
	case 2: return "Fade de saída"
	}
	return trans_mode_name(trans_mode_from_panel(kind))
}

// Trilhas DINÂMICAS (estilo NLE). O índice da trilha carrega o tipo: vídeo ocupa a faixa
// FIXA [0, MAXV) e áudio a faixa FIXA [MAXV, MAXV+MAXA). Manter a base do áudio fixa em MAXV é o
// que permite adicionar/remover trilhas de vídeo SEM re-indexar os segmentos de áudio. `g_nv`/`g_na`
// contam quantas trilhas de cada tipo estão VISÍVEIS agora (o resto da faixa fica reservado/oculto).
MAXV :: 12 // capacidade máx de trilhas de VÍDEO  (índices 0..MAXV-1)
MAXA :: 12 // capacidade máx de trilhas de ÁUDIO  (índices MAXV..MAXV+MAXA-1)
MAXTRACKS :: MAXV + MAXA
g_nv: int = 3 // trilhas de vídeo visíveis (V1..Vg_nv)
g_na: int = 2 // trilhas de áudio visíveis (A1..Ag_na)
is_audio_track :: proc(t: int) -> bool { return t >= MAXV }
// cria uma trilha nova e devolve seu índice (-1 se atingiu a capacidade). Vídeo entra no TOPO
// (maior índice = vence o compositing); áudio entra embaixo. Nenhum re-index: a base é fixa.
add_video_track :: proc() -> int { if g_nv >= MAXV do return -1; g_nv += 1; return g_nv - 1 }
add_audio_track :: proc() -> int { if g_na >= MAXA do return -1; g_na += 1; return MAXV + g_na - 1 }
track_muted:  [MAXTRACKS]bool // trilha silenciada (não toca áudio nenhum dos seus segmentos)
track_locked: [MAXTRACKS]bool // trilha bloqueada: seus segmentos não movem, aparam nem cortam
track_hidden: [MAXTRACKS]bool // trilha de vídeo oculta: seus segmentos não aparecem no preview nem no export (áudio continua)
MAX_SEGS :: 64
segs:  [MAX_SEGS]Seg
nsegs: int

// EFEITO como CLIPE na timeline (estilo NLE): ocupa [start, start+dur] numa faixa própria
// acima das trilhas e aplica seu efeito VISUAL a todo o quadro durante esse intervalo. Cada
// clipe guarda seus PRÓPRIOS parâmetros (editáveis ao dar duplo-clique).
// kind: 0 Distorção | 1 RGB | 2 Pixelizar | 3 Desfoque | 4 Granulação | 5 Espelhar
//       | 6 Nitidez | 7 Holofote | 8 Tremor | 9 Posterizar | 10 Inverter | 11 Onda
//       | 12 Matiz | 13 Brilho | 14 Caleidoscópio | 15 Varredura | 16 Contorno
//       | 17 Desfoque local (só uma região) | 18 Chroma key (fundo verde/azul)
FX_DISTORT   :: 0
FX_RGB       :: 1
FX_PIXEL     :: 2
FX_BLUR      :: 3
FX_GRAIN     :: 4
FX_MIRROR    :: 5
FX_SHARP     :: 6
FX_SPOT      :: 7
FX_SHAKE     :: 8
FX_POSTER    :: 9
FX_INVERT    :: 10
FX_WAVE      :: 11
FX_HUE       :: 12
FX_GLOW      :: 13
FX_KALEIDO   :: 14
FX_SCAN      :: 15
FX_EDGE      :: 16
FX_BLUR_PART :: 17
FX_CHROMA    :: 18
MotionKey :: struct { t, x, y: f32 }
MOTION_MAX :: 451
FxSeg :: struct {
	motion_n: int,
	motion: [MOTION_MAX]MotionKey,
	kind:   int,
	track:  int, // trilha de VÍDEO onde o efeito está (afeta essa trilha e as ABAIXO dela: índice <= track)
	start, dur: f32,
	amount: f32, // Distorção: intensidade | RGB: intensidade da separação | Chroma: similaridade
	radius: f32, // Distorção: raio | Chroma: suavidade da borda (blend)
	cx, cy: f32, // Distorção: centro (offset do meio)
	wobble: f32, // Distorção: tremor
	speed:  f32, // Distorção: velocidade do tremor
	angle:  f32, // RGB: direção | Chroma: <0.5 verde, senão azul | Espelhar/Desfoque local: forma
}
MAX_FX :: 32
fxsegs:      [MAX_FX]FxSeg
nfx:         int
fx_sel:      int = -1 // clipe de efeito selecionado (-1 = nenhum)
fxlib_drag:  int = -1 // índice em fx_lib sendo arrastado do painel p/ a timeline
fx_marked:   [MAX_FX]bool // seleção múltipla (Ctrl/Shift+clique, marquee); mover/Delete em grupo

// --- undo/redo: segmentos por valor + cópias profundas dos dados de texto.
// Detecção AUTOMÁTICA: qualquer mudança no documento vira uma entrada quando a
// interação assenta (fora de arrasto/slider), sem instrumentar cada operação. ---
// g_nv/g_na entram no snapshot: sem eles, desfazer podia devolver um segmento a uma
// trilha removida (track_row negativo = desenhado sobre a régua e inalcançável)
Snapshot :: struct {
	w, h: int,
	keep_resolution, ar_auto: bool,
	texts: [dynamic]Text_History_State, // dono; mover entre pilhas, não duplicar ponteiros
	// Owned slices keep large motion trajectories off the Windows thread stack.
	segs: []Seg, nsegs: int, fxsegs: []FxSeg, nfx: int, nv, na: int,
	// flags da TRILHA: sem elas, silenciar/bloquear/ocultar não desfaz e some ao reabrir
	muted, locked, hidden: [MAXTRACKS]bool,
}
MAX_UNDO :: 100
undo_stack: [MAX_UNDO]Snapshot
undo_top:   int
redo_stack: [MAX_UNDO]Snapshot
redo_top:   int
committed:  Snapshot // último estado estável (baseline p/ detectar mudança)
committed_ok: bool

// ---------- timeline / navegação (opera sobre os segmentos colocados) ----------
seg_src :: proc(si: int) -> ^Clip { return &clips[segs[si].src] } // fonte do segmento
seg_ready :: proc(si: int) -> bool { return media_ready(segs[si].src) }

// o segmento conta como OBSTÁCULO nas checagens de colisão? Mídia ainda IMPORTANDO
// bloqueia (com seg_ready dava p/ soltar/mover/colar outro clipe em cima durante o
// import assíncrono — a sobreposição só aparecia quando o probe terminava, violando
// o invariante). Só mídia FALHA ou removida (tombstone) não bloqueia.
seg_blocks :: proc(si: int) -> bool {
	s := segs[si].src
	if s < 0 || s >= nclips do return false
	return !clips[s].closed && !intrinsics.atomic_load(&clips[s].failed)
}

// a mídia i tem pelo menos um segmento na timeline? (p/ o selo "na timeline" no bin)
src_placed :: proc(i: int) -> bool {
	for k in 0 ..< nsegs do if segs[k].src == i do return true
	return false
}

// (botão "+" da miniatura do bin) coloca a mídia na timeline a partir do PLAYHEAD, empurrando
// p/ o 1º vão livre da trilha — mesma regra do drop do bin, sem precisar arrastar.
// Áudio vai p/ trilha de áudio; vídeo/imagem/texto p/ V1.
bin_add_to_timeline :: proc(i: int) {
	if i < 0 || i >= nclips do return
	c := &clips[i]
	if !media_ready(i) do return
	tr := free_track_from(track_for_media(i, 0))
	if tr < 0 { set_toast("Trilha bloqueada"); return }
	start := mag_on(tr) ? magnetic_pack(tr, -1, -1, st.playhead, c.dur) : free_start(tr, -1, st.playhead, c.dur)
	si := add_seg(i, start, 0, c.dur, tr)
	if si < 0 do return // add_seg já avisa (timeline cheia)
	queue_resolution(c)
	selected = si; bin_sel = -1; insp_tab = 0
	seek_global(st.playhead)
	set_toast(rl.TextFormat("%s adicionado à timeline", cs(c.name)))
}

// cria um segmento (colocação na timeline) na trilha `track`. Retorna o índice, ou -1 se lotado.
add_seg :: proc(src: int, start, in_off, dur: f32, track := 0) -> int {
	if nsegs >= MAX_SEGS { set_toast("Máximo de segmentos na timeline"); return -1 }
	segs[nsegs] = Seg{ src = src, track = track, start = max(0, start), in_off = in_off, dur = dur, vol = 1, scale = 1, opacity = 1, speed = 1 }
	seg_marked[nsegs] = false // novo segmento nasce desmarcado
	nsegs += 1
	return nsegs - 1
}

// reajusta os fades à duração ATUAL do segmento. Chame sempre que `dur` encolher: o clamp
// só existia no arrasto das alças, então aparar/mudar a velocidade/cortar deixavam para trás
// um fade maior que o clipe — a prévia (seg_gain, que divide por fade_in) e o export
// (afade com st negativo) passavam a aplicar curvas DIFERENTES no mesmo trecho.
clamp_fades :: proc(sg: ^Seg) {
	sg.fade_in  = clamp(sg.fade_in,  0, sg.dur)
	sg.fade_out = clamp(sg.fade_out, 0, sg.dur)
	if sg.fade_in + sg.fade_out > sg.dur do sg.fade_out = max(0, sg.dur - sg.fade_in)
	// fade PRETO: as duas rampas no mesmo clipe não podem somar mais que dur
	// (o arrasto de cada alça ia até 0.9*dur sozinho — as duas juntas estouravam)
	sg.vfin  = clamp(sg.vfin,  0, sg.dur)
	sg.vfout = clamp(sg.vfout, 0, sg.dur)
	if sg.vfin + sg.vfout > sg.dur do sg.vfout = max(0, sg.dur - sg.vfin)
}

// (main, todo frame) reajusta os fades de TODOS os segmentos — mas só com a interação
// ASSENTADA. O clamp é destrutivo: rodando a cada frame do arrasto do slider de velocidade
// (ou do aparo), ir até 4x cortava os fades e voltar a 1x devolvia a duração mas não eles.
// Aqui o corte só acontece quando o usuário solta, então o vai-e-volta dentro do mesmo
// arrasto não perde nada. Roda antes do history_tick p/ o ajuste entrar no mesmo passo de
// undo da edição que o causou.
fades_settle :: proc() {
	if edit_in_progress() do return
	for i in 0 ..< nsegs do clamp_fades(&segs[i])
}

// primeira trilha NÃO travada a partir de `tr`, dentro do MESMO tipo (vídeo/áudio); procura
// para cima e depois dá a volta. -1 = todas travadas. Sem isto, o "+" da miniatura do bin, o
// botão Texto e a colocação automática do import furavam o cadeado que a timeline promete.
free_track_from :: proc(tr: int) -> int {
	lo, hi := 0, g_nv
	if is_audio_track(tr) { lo, hi = MAXV, MAXV + g_na }
	t := clamp(tr, lo, hi - 1)
	for k := t; k < hi; k += 1 do if !track_locked[k] do return k
	for k := lo; k < t; k += 1 do if !track_locked[k] do return k
	return -1
}

// volume efetivo do segmento em `t` (tempo absoluto da timeline): vol × mudo × envelope
// de fade in/out. Aplicado a cada frame no stream ativo via SetMusicVolume.
seg_gain :: proc(si: int, t: f32) -> f32 {
	if si < 0 || si >= nsegs do return 1
	sg := segs[si]
	if sg.muted || track_muted[sg.track] do return 0
	g := sg.vol
	p := t - sg.start // posição dentro do segmento (0..dur)
	if sg.fade_in  > 0.001 && p < sg.fade_in            do g *= clamp(p / sg.fade_in, 0, 1)
	if sg.fade_out > 0.001 && p > sg.dur - sg.fade_out  do g *= clamp((sg.dur - p) / sg.fade_out, 0, 1)
	return max(0, g)
}

// EFEITOS ocupam a trilha como um clipe: um fxseg na trilha `tr` cobre [start,dur)? (≠ mv; encostar não conta)
fx_hit :: proc(tr, mv: int, start, dur: f32) -> bool {
	for k in 0 ..< nfx {
		if k == mv || fxsegs[k].track != tr do continue
		if start < fxsegs[k].start + fxsegs[k].dur - 0.001 && start + dur > fxsegs[k].start + 0.001 do return true
	}
	return false
}
// colisão/paredes/encaixe do PRÓPRIO efeito (≠ mv): contra segs de vídeo E outros efeitos da trilha.
fx_busy :: proc(tr, mv: int, start, dur: f32) -> bool {
	for i in 0 ..< nsegs do if seg_blocks(i) && segs[i].track == tr && start < segs[i].start + segs[i].dur - 0.001 && start + dur > segs[i].start + 0.001 do return true
	return fx_hit(tr, mv, start, dur)
}
fx_wall_r :: proc(tr, mv: int, x: f32) -> f32 { // menor início > x (seg ou fx) — parede à direita
	w: f32 = 1e30
	for i in 0 ..< nsegs do if seg_blocks(i) && segs[i].track == tr && segs[i].start >= x - 0.001 && segs[i].start < w do w = segs[i].start
	for k in 0 ..< nfx do if k != mv && fxsegs[k].track == tr && fxsegs[k].start >= x - 0.001 && fxsegs[k].start < w do w = fxsegs[k].start
	return w
}
// menor início de EFEITO ≥ x na trilha. Igual ao fx_wall_r, mas SEM o laço de segmentos —
// para quem já tem o próprio laço de segs e precisa excluir um deles: o `mv` do fx_wall_r
// só filtra efeitos, então não existe forma de pedir "ignore este segmento" por lá.
fx_wall_after :: proc(tr: int, x: f32) -> f32 {
	w: f32 = 1e30
	for k in 0 ..< nfx do if fxsegs[k].track == tr && fxsegs[k].start >= x && fxsegs[k].start < w do w = fxsegs[k].start
	return w
}

// duração que o seg `si` pode assumir sem invadir o vizinho da direita, o clipe de efeito da
// trilha, ou o fim da fonte (`src_left`). `want` é a duração pedida.
// Isto mora fora do draw porque a versão inline chamava `fx_wall_r(track, -1, start+0.001)`:
// o `x - 0.001` de dentro dele cancela o épsilon do chamador, a condição vira
// `segs[i].start >= sg.start` e o PRÓPRIO segmento selecionado entrava como parede. O limite
// dava `start`, a duração dava zero, e qualquer mexida no controle de velocidade encolhia o
// clipe para o piso de 0,05 s — perdendo o trecho editado.
speed_fit_dur :: proc(si: int, want, src_left: f32) -> f32 {
	sg := segs[si]
	limit := f32(1e9)
	for j in 0 ..< nsegs {
		if j == si || segs[j].track != sg.track do continue
		if segs[j].start >= sg.start + 0.001 do limit = min(limit, segs[j].start)
	}
	// os clipes de EFEITO da trilha também são parede: todo o resto do código os trata como
	// ocupantes exclusivos (overlaps_any, fx_free_start, o arrasto) e o check_invariants cobra
	// isso ("efeito sobrepõe o seg"). Sem eles no limite, desacelerar esticava o clipe por
	// cima de um efeito e o build de debug panicava.
	limit = min(limit, fx_wall_after(sg.track, sg.start + 0.001))
	return max(0.05, min(want, limit - sg.start, src_left))
}

// desliza o que está à direita de `old_end` na trilha do seg `si` (outros clipes +
// efeitos). Mesma ideia do ripple do Delete: o vão/aperto da velocidade não deixa
// o vizinho do corte encostar e virar parede.
speed_ripple :: proc(si: int, old_end, delta: f32) {
	if si < 0 || si >= nsegs || abs(delta) < 0.0001 do return
	tr := segs[si].track
	for j in 0 ..< nsegs {
		if j == si || segs[j].track != tr do continue
		if segs[j].start >= old_end - 0.001 do segs[j].start = max(0, segs[j].start + delta)
	}
	for k in 0 ..< nfx {
		if fxsegs[k].track != tr do continue
		if fxsegs[k].start >= old_end - 0.001 do fxsegs[k].start = max(0, fxsegs[k].start + delta)
	}
}

// áudio separado que ainda está sincronizado com o vídeo (ou o inverso): mesma
// fonte, mesmo recorte, mesma duração e velocidade. -1 se não houver.
speed_twin :: proc(si: int) -> int {
	if si < 0 || si >= nsegs do return -1
	sg := segs[si]
	for j in 0 ..< nsegs {
		if j == si || segs[j].src != sg.src || segs[j].aonly == sg.aonly do continue
		if abs(segs[j].start - sg.start) > 0.02 do continue
		if abs(segs[j].in_off - sg.in_off) > 0.02 do continue
		if abs(segs[j].dur - sg.dur) > 0.02 do continue
		if abs(seg_speed(j) - seg_speed(si)) > 0.001 do continue
		return j
	}
	return -1
}

// aplica velocidade nova: preserva o trecho da fonte (`dur*speed`) e recalcula a
// duração na timeline. O resto da trilha desliza pelo delta — senão acelerar
// encolhia o clipe, o vizinho do corte virava parede, e voltar a 1x não devolvia
// a parte acelerada. Áudio separado que ainda está em sincronia acompanha.
apply_seg_speed :: proc(si: int, new_speed: f32) {
	if si < 0 || si >= nsegs || track_locked[segs[si].track] do return
	c := seg_src(si)
	if c.is_img || c.is_text do return
	nsp := new_speed <= 0 ? f32(1) : new_speed
	osp := seg_speed(si)
	if abs(nsp - osp) < 0.0001 do return
	sg := &segs[si]
	span := sg.dur * osp
	src_left := max(f32(0), (c.dur - sg.in_off) / nsp)
	new_dur := max(f32(0.05), min(span / nsp, src_left))
	twin := speed_twin(si)
	fit :: proc(k: int, nsp, new_dur: f32) {
		old_end := segs[k].start + segs[k].dur
		delta := new_dur - segs[k].dur
		segs[k].speed = nsp
		segs[k].dur = new_dur
		speed_ripple(k, old_end, delta)
	}
	fit(si, nsp, new_dur)
	if twin >= 0 && !track_locked[segs[twin].track] do fit(twin, nsp, new_dur)
}

fx_free_start :: proc(tr, mv: int, proposed, dur: f32) -> f32 { // empurra p/ a direita até um vão livre
	s := max(0, proposed)
	for _ in 0 ..< nsegs + nfx + 1 {
		hit := f32(-1)
		for i in 0 ..< nsegs do if seg_blocks(i) && segs[i].track == tr && s < segs[i].start+segs[i].dur-0.001 && s+dur > segs[i].start+0.001 { hit = segs[i].start+segs[i].dur; break }
		if hit < 0 do for k in 0 ..< nfx do if k != mv && fxsegs[k].track == tr && s < fxsegs[k].start+fxsegs[k].dur-0.001 && s+dur > fxsegs[k].start+0.001 { hit = fxsegs[k].start+fxsegs[k].dur; break }
		if hit < 0 do break
		s = hit
	}
	return s
}

// invasão/paredes/encaixe são POR TRILHA: segmentos só conflitam com os da MESMA trilha.
// [start, start+dur) invade outro segmento da trilha `tr`? (encostar não conta) — efeitos incluídos
overlaps_any :: proc(tr, moving: int, start, dur: f32) -> bool {
	for i in 0 ..< nsegs {
		if i == moving || !seg_blocks(i) || segs[i].track != tr do continue
		if start < segs[i].start + segs[i].dur - 0.001 && start + dur > segs[i].start + 0.001 do return true
	}
	return fx_hit(tr, -1, start, dur) // vídeo não invade um efeito
}

// seleção múltipla de segmentos: contagem, limpeza, e invasão ignorando TODOS os marcados
seg_marks_count :: proc() -> int { n := 0; for k in 0 ..< nsegs do if seg_marked[k] do n += 1; return n }
seg_clear_marks :: proc() { for k in 0 ..< MAX_SEGS do seg_marked[k] = false }
fx_marks_count :: proc() -> int { n := 0; for k in 0 ..< nfx do if fx_marked[k] do n += 1; return n }
fx_clear_marks :: proc() { for k in 0 ..< MAX_FX do fx_marked[k] = false }
// outro efeito NÃO marcado (e ≠ mv) na trilha cobre [start,dur)? Marcados se movem juntos.
fx_hit_unmarked :: proc(tr, mv: int, start, dur: f32) -> bool {
	for k in 0 ..< nfx {
		if k == mv || fx_marked[k] || fxsegs[k].track != tr do continue
		if start < fxsegs[k].start + fxsegs[k].dur - 0.001 && start + dur > fxsegs[k].start + 0.001 do return true
	}
	return false
}
fx_busy_unmarked :: proc(tr, mv: int, start, dur: f32) -> bool {
	for i in 0 ..< nsegs do if seg_blocks(i) && segs[i].track == tr && start < segs[i].start + segs[i].dur - 0.001 && start + dur > segs[i].start + 0.001 do return true
	return fx_hit_unmarked(tr, mv, start, dur)
}
// o grupo marcado de efeitos cabe no deslocamento (dr linhas, dl segundos)?
fx_group_fits :: proc(dr: int, dl: f32) -> bool {
	for k in 0 ..< nfx {
		if !fx_marked[k] || track_locked[fxsegs[k].track] do continue
		d := track_shift_rows(fxsegs[k].track, dr)
		if d < 0 || d >= g_nv || track_locked[d] do return false
		if fx_busy_unmarked(d, k, fxsegs[k].start + dl, fxsegs[k].dur) do return false
	}
	return true
}
// [start,start+dur) na trilha tr invade algum segmento NÃO-marcado? (p/ mover o grupo)
overlaps_nonmarked :: proc(tr: int, start, dur: f32) -> bool {
	for i in 0 ..< nsegs {
		// um marcado em trilha TRAVADA não vai se mover — conta como obstáculo (senão
		// o grupo aterrissava em cima dele: sobreposição real na mesma trilha)
		if (seg_marked[i] && !track_locked[segs[i].track]) || !seg_blocks(i) || segs[i].track != tr do continue
		if start < segs[i].start + segs[i].dur - 0.001 && start + dur > segs[i].start + 0.001 do return true
	}
	return fx_hit(tr, -1, start, dur)
}

// fim do vizinho imediatamente à esquerda de x na trilha `tr` (0 se nenhum) — inclui efeitos.
left_wall :: proc(tr, moving: int, x: f32) -> f32 {
	w: f32 = 0
	for i in 0 ..< nsegs {
		if i == moving || !seg_blocks(i) || segs[i].track != tr do continue
		e := segs[i].start + segs[i].dur
		if e <= x + 0.001 && e > w do w = e
	}
	for k in 0 ..< nfx do if fxsegs[k].track == tr { e := fxsegs[k].start + fxsegs[k].dur; if e <= x + 0.001 && e > w do w = e }
	return w
}

// início do vizinho imediatamente à direita de x na trilha `tr` (+inf se nenhum) — inclui efeitos.
right_wall :: proc(tr, moving: int, x: f32) -> f32 {
	w: f32 = 1e30
	for i in 0 ..< nsegs {
		if i == moving || !seg_blocks(i) || segs[i].track != tr do continue
		if segs[i].start >= x - 0.001 && segs[i].start < w do w = segs[i].start
	}
	for k in 0 ..< nfx do if fxsegs[k].track == tr && fxsegs[k].start >= x - 0.001 && fxsegs[k].start < w do w = fxsegs[k].start
	return w
}

// posição livre >= proposed p/ um clipe de `dur` na trilha `tr`: empurra p/ a direita enquanto invadir
// (segmentos E efeitos — o vídeo não pode cair em cima de um efeito)
free_start :: proc(tr, moving: int, proposed, dur: f32) -> f32 {
	s := max(0, proposed)
	for _ in 0 ..< nsegs + nfx + 1 {
		hit := f32(-1)
		for i in 0 ..< nsegs {
			if i == moving || !seg_blocks(i) || segs[i].track != tr do continue
			if s < segs[i].start + segs[i].dur - 0.001 && s + dur > segs[i].start + 0.001 { hit = segs[i].start + segs[i].dur; break }
		}
		if hit < 0 do for k in 0 ..< nfx do if fxsegs[k].track == tr && s < fxsegs[k].start+fxsegs[k].dur-0.001 && s+dur > fxsegs[k].start+0.001 { hit = fxsegs[k].start + fxsegs[k].dur; break }
		if hit < 0 do break
		s = hit // vai pro fim do que invadiu
	}
	return s
}

timeline_dur :: proc() -> f32 {
	d: f32 = 0
	for i in 0 ..< nsegs {
		if seg_ready(i) do d = max(d, segs[i].start + segs[i].dur)
	}
	return d
}

// ---------- modo ASSERT de invariantes (debug) ----------
// Valida 1x por frame as regras estruturais que o resto do código ASSUME (mantidas
// por mover/aparar/cortar/colar/remover): corrupção silenciosa vira crash com dump
// da timeline e mensagem NA HORA em que acontece, não 20 features depois. Liga com
// -define:INVARIANTS=true (o build -debug já vem ligado); no release a chamada
// desaparece via @(disabled). Custo: O(nsegs²) com nsegs<=64 — desprezível.
INVARIANTS :: #config(INVARIANTS, ODIN_DEBUG)

inv_bad :: proc(v: f32) -> bool { return v != v || abs(v) > 1e18 } // NaN ou ±inf

// a linha de segmento do .ovp descreve um seg que o resto do programa aguenta?
// O `.ovp` é texto: pode vir truncado, editado à mão, ou de uma sessão com mais mídias do que
// MAX_CLIPS (import_media devolve -1 e nclips para de crescer, mas as linhas de seg continuam
// citando os índices antigos). E `src` vira índice de `clips` dentro de seg_ready/seg_src sem
// nenhuma checagem adiante — um valor fora da faixa derrubava o processo no primeiro frame,
// levando junto o projeto que ainda não tinha sido salvo. As condições são as mesmas que o
// check_invariants cobra de um seg vivo; recusar a linha inteira é melhor que inventar uma
// fonte e cair depois, longe daqui.
seg_line_ok :: proc(src, start, in_off, dur: f32) -> bool {
	if inv_bad(src) || int(src) < 0 || int(src) >= nclips do return false
	if inv_bad(start) || inv_bad(in_off) || inv_bad(dur) do return false
	return dur > 0.01 && in_off >= -0.001
}

inv_fail :: proc(msg: string, args: ..any) -> ! {
	fmt.eprintfln("---- INVARIANTE VIOLADA ----")
	fmt.eprintfln("nsegs=%d nclips=%d nfx=%d g_nv=%d g_na=%d playhead=%.3f playing=%v play_clip=%d selected=%d drag_clip=%d drag=%v",
		nsegs, nclips, nfx, g_nv, g_na, st.playhead, st.playing, play_clip, selected, drag_clip, st.drag)
	for i in 0 ..< nsegs {
		s := segs[i]
		fmt.eprintfln("  seg %d: src=%d track=%d start=%.3f dur=%.3f in_off=%.3f speed=%.2f vol=%.2f aonly=%v ready=%v",
			i, s.src, s.track, s.start, s.dur, s.in_off, s.speed, s.vol, s.aonly,
			s.src >= 0 && s.src < nclips && seg_ready(i))
	}
	for k in 0 ..< nfx {
		f := fxsegs[k]
		fmt.eprintfln("  fx %d: kind=%d track=%d start=%.3f dur=%.3f", k, f.kind, f.track, f.start, f.dur)
	}
	fmt.panicf(msg, ..args)
}

@(disabled=!INVARIANTS)
check_invariants :: proc() {
	// contadores e índices globais dentro das faixas
	if nsegs < 0 || nsegs > MAX_SEGS do inv_fail("nsegs fora da faixa: %d", nsegs)
	if nclips < 0 || nclips > MAX_CLIPS do inv_fail("nclips fora da faixa: %d", nclips)
	if nfx < 0 || nfx > MAX_FX do inv_fail("nfx fora da faixa: %d", nfx)
	if seg_clipbrd_n < 0 || seg_clipbrd_n > MAX_SEGS do inv_fail("clipboard fora da faixa: %d", seg_clipbrd_n)
	if g_nv < 1 || g_nv > MAXV do inv_fail("g_nv fora da faixa: %d", g_nv)
	if g_na < 1 || g_na > MAXA do inv_fail("g_na fora da faixa: %d", g_na)
	if inv_bad(st.playhead) || st.playhead < -0.001 do inv_fail("playhead inválido: %v", st.playhead)
	if selected < -1 || selected >= nsegs do inv_fail("selected fora da faixa: %d (nsegs=%d)", selected, nsegs)
	if drag_clip < -1 || drag_clip >= nsegs do inv_fail("drag_clip fora da faixa: %d (nsegs=%d)", drag_clip, nsegs)
	if sel_trans < -1 || sel_trans >= nsegs do inv_fail("sel_trans fora da faixa: %d (nsegs=%d)", sel_trans, nsegs)
	if play_clip < -1 || play_clip >= nsegs do inv_fail("play_clip fora da faixa: %d (nsegs=%d)", play_clip, nsegs)
	if bin_sel < -1 || bin_sel >= nclips do inv_fail("bin_sel fora da faixa: %d (nclips=%d)", bin_sel, nclips)
	if src_preview < -1 || src_preview >= nclips do inv_fail("src_preview fora da faixa: %d (nclips=%d)", src_preview, nclips)
	// o relógio-mestre precisa de fonte pronta e com áudio
	if play_clip >= 0 {
		if !seg_ready(play_clip) do inv_fail("play_clip %d com fonte não-pronta", play_clip)
		if !seg_src(play_clip).src_audio do inv_fail("play_clip %d é o relógio mas a fonte não tem áudio", play_clip)
	}
	for i in 0 ..< nsegs {
		s := segs[i]
		if s.src < 0 || s.src >= nclips do inv_fail("seg %d: src %d fora da faixa (nclips=%d)", i, s.src, nclips)
		if clips[s.src].closed do inv_fail("seg %d aponta p/ mídia removida (tombstone %d)", i, s.src)
		if inv_bad(s.start) || inv_bad(s.dur) || inv_bad(s.in_off) || inv_bad(s.speed) || inv_bad(s.vol) || inv_bad(s.fade_in) || inv_bad(s.fade_out) {
			inv_fail("seg %d com NaN/inf (start=%v dur=%v in_off=%v speed=%v)", i, s.start, s.dur, s.in_off, s.speed)
		}
		if s.start < -0.001 do inv_fail("seg %d: start negativo %.3f", i, s.start)
		if s.dur <= 0.01 do inv_fail("seg %d: dur %.4f (vazio/negativo)", i, s.dur)
		if s.in_off < -0.001 do inv_fail("seg %d: in_off negativo %.3f", i, s.in_off)
		if s.speed < 0 do inv_fail("seg %d: speed negativa %.3f", i, s.speed)
		if s.track < 0 || s.track >= MAXTRACKS do inv_fail("seg %d: trilha %d fora da faixa", i, s.track)
		// áudio (mídia só-áudio ou áudio separado) vive nas trilhas de áudio; vídeo nas de vídeo
		al := clips[s.src].is_audio || s.aonly
		if al && !is_audio_track(s.track) do inv_fail("seg %d é áudio mas está na trilha de vídeo %d", i, s.track)
		if !al && is_audio_track(s.track) do inv_fail("seg %d é vídeo mas está na trilha de áudio %d", i, s.track)
		// o trecho recortado cabe na fonte (imagem/texto esticam livre — sem fim real)
		if !clips[s.src].is_img && !clips[s.src].is_text && media_ready(s.src) && seg_src_out(i) > clips[s.src].dur + 0.05 {
			inv_fail("seg %d consome além do fim da fonte: out=%.3f > dur=%.3f", i, seg_src_out(i), clips[s.src].dur)
		}
	}
	// segmentos de uma mesma trilha NUNCA se sobrepõem (invariante do mover/aparar/colar/drop)
	for i in 0 ..< nsegs do for j in i + 1 ..< nsegs {
		if segs[i].track != segs[j].track do continue
		ov := min(segs[i].start + segs[i].dur, segs[j].start + segs[j].dur) - max(segs[i].start, segs[j].start)
		if ov > 0.005 do inv_fail("segs %d e %d sobrepõem %.3fs na trilha %d", i, j, ov, segs[i].track)
	}
	// efeitos: trilha de vídeo válida e exclusividade de espaço (fx×fx e fx×seg)
	for k in 0 ..< nfx {
		f := fxsegs[k]
		if inv_bad(f.start) || inv_bad(f.dur) do inv_fail("fx %d com NaN/inf", k)
		if f.dur <= 0.01 do inv_fail("fx %d: dur %.4f", k, f.dur)
		if f.track < 0 || f.track >= MAXV do inv_fail("fx %d: trilha %d fora da faixa de vídeo", k, f.track)
		for j in k + 1 ..< nfx {
			if fxsegs[j].track != f.track do continue
			ov := min(f.start + f.dur, fxsegs[j].start + fxsegs[j].dur) - max(f.start, fxsegs[j].start)
			if ov > 0.005 do inv_fail("efeitos %d e %d sobrepõem %.3fs na trilha %d", k, j, ov, f.track)
		}
		for i in 0 ..< nsegs {
			if segs[i].track != f.track do continue
			ov := min(f.start + f.dur, segs[i].start + segs[i].dur) - max(f.start, segs[i].start)
			if ov > 0.005 do inv_fail("efeito %d sobrepõe o seg %d em %.3fs na trilha %d", k, i, ov, f.track)
		}
	}
}

// ---- copiar/colar segmentos (Ctrl+C/X/V/D) ----
// a área de transferência guarda VALORES de Seg (struct puro, sem recursos):
// sobrevive a remoção/undo e traz junto transform/volume/fades/velocidade/efeitos.
// `start` fica absoluto; o colar desloca o CONJUNTO p/ o destino (posições
// relativas preservadas). A mídia-fonte é validada na hora de colar.
seg_clipbrd:   [MAX_SEGS]Seg
seg_clipbrd_n: int

// o que o último Copiar colocou na área de transferência: Colar aqui / Ctrl+V
// seguem isto (senão "Copiar efeito" + "Colar aqui" colava um clipe de vídeo antigo).
ClipbrdKind :: enum { None, Segs, Fx }
clipbrd_kind: ClipbrdKind

// ---- copiar/colar AJUSTES do clipe (menu: "Copiar ajustes" / "Colar ajustes") ----
// snapshot de TUDO que o inspector muda no vídeo (transform, cor, recorte, velocidade,
// fades, volume) + os clipes de efeito de faixa que o cobriam. Não copia mídia/tempo.
FxClipbrd :: struct {
	has_seg:   bool, // tem parâmetros por-clipe (inspector)
	cover:     bool, // colar fx cobrindo o destino inteiro (veio de um clipe de efeito)
	src_track: int,  // trilha do clipe-fonte (p/ preservar o offset V1→V2 etc.)
	attr:      Seg,  // snapshot; src/track/start/in_off/dur/aonly são ignorados no colar
	nfx: int,
	fx:  [MAX_FX]FxSeg,
}
fx_clipbrd: FxClipbrd

fx_clipbrd_ok :: proc() -> bool { return fx_clipbrd.has_seg || fx_clipbrd.nfx > 0 }

// o clipe tem alguma mudança de inspector (≠ padrão)?
seg_has_adjustments :: proc(sg: Seg) -> bool {
	s := sg.scale <= 0 ? 1 : sg.scale
	o := sg.opacity
	sp := sg.speed <= 0 ? 1 : sg.speed
	v := sg.vol == 0 ? 1 : sg.vol
	cropped := sg.crop_w > 0.001 && sg.crop_h > 0.001 && (sg.crop_w < 0.999 || sg.crop_h < 0.999)
	return key_any(sg.anim) || fx_any(sg) ||
		abs(s - 1) > 0.001 || abs(sg.px) > 0.001 || abs(sg.py) > 0.001 || abs(sg.rot) > 0.5 || abs(o - 1) > 0.001 ||
		cropped || sg.zoom_anim ||
		abs(sp - 1) > 0.001 ||
		sg.vfin > 0.01 || sg.vfout > 0.01 || sg.trans > 0.01 ||
		abs(v - 1) > 0.001 || sg.muted || sg.fade_in > 0.01 || sg.fade_out > 0.01
}

// o efeito k cobre o segmento si E o rege (trilha do efeito >= trilha do clipe)?
fx_covers_seg :: proc(k, si: int) -> bool {
	if k < 0 || k >= nfx || si < 0 || si >= nsegs do return false
	e := fxsegs[k]; sg := segs[si]
	if e.track < sg.track do return false
	ov := min(e.start + e.dur, sg.start + sg.dur) - max(e.start, sg.start)
	return ov > 0.005
}

// escolhe uma trilha de VÍDEO livre p/ um efeito colado sobre o clipe `si`.
// tenta preservar o offset relativo à trilha-fonte; nunca pousa em cima do próprio destino.
fx_place_track :: proc(si: int, src_fx_track: int, start, dur: f32) -> int {
	if si < 0 || si >= nsegs do return -1
	dest := segs[si].track
	want := dest + (src_fx_track - fx_clipbrd.src_track)
	if want == dest do want = dest + 1
	if want < 0 do want = dest + 1
	free := proc(tr, dest: int, start, dur: f32) -> bool {
		if tr < 0 || tr >= g_nv || tr == dest || track_locked[tr] do return false
		return !fx_busy(tr, -1, start, dur)
	}
	if free(want, dest, start, dur) do return want
	if want >= g_nv {
		if nt := add_video_track(); free(nt, dest, start, dur) do return nt
	}
	for t in 0 ..< g_nv do if free(t, dest, start, dur) do return t
	if nt := add_video_track(); free(nt, dest, start, dur) do return nt
	return -1
}

add_fxseg_copy :: proc(src: FxSeg, start: f32, track: int) -> int {
	if nfx >= MAX_FX { set_toast("Máximo de efeitos na timeline"); return -1 }
	f := src
	f.start = max(0, start)
	f.track = clamp(track, 0, g_nv - 1)
	if f.dur < 0.3 do f.dur = 0.3
	fxsegs[nfx] = f
	nfx += 1
	return nfx - 1
}

// captura TODOS os ajustes do clipe (inspector) e os efeitos de faixa que o cobrem
copy_effects :: proc(si: int) -> bool {
	if si < 0 || si >= nsegs || !seg_ready(si) { set_toast("Selecione um clipe na timeline"); return false }
	if seg_audio_like(si) { set_toast("Ajustes só em clipes de vídeo"); return false }
	fx_clipbrd = {}
	sg := segs[si]
	fx_clipbrd.attr = sg
	fx_clipbrd.has_seg = seg_has_adjustments(sg)
	fx_clipbrd.src_track = sg.track
	n := 0
	for k in 0 ..< nfx {
		if !fx_covers_seg(k, si) do continue
		c := fxsegs[k]
		c.start = fxsegs[k].start - sg.start // relativo ao clipe
		fx_clipbrd.fx[n] = c
		n += 1
	}
	fx_clipbrd.nfx = n
	// o drop de um efeito na MESMA trilha do vídeo empurra p/ o vão ao lado
	// (não pode sobrepor). Sem este fallback o copiar do clipe dizia "não tem
	// efeitos" e o Colar efeitos ficava cinza.
	if n == 0 {
		best := -1; bd := f32(1e30)
		for k in 0 ..< nfx {
			if fxsegs[k].track != sg.track do continue
			d: f32 = 0
			e1 := fxsegs[k].start + fxsegs[k].dur
			s1 := sg.start + sg.dur
			if e1 < sg.start + 0.001 do d = sg.start - e1
			else if fxsegs[k].start > s1 - 0.001 do d = fxsegs[k].start - s1
			if d < bd { bd = d; best = k }
		}
		if best >= 0 {
			c := fxsegs[best]
			c.start = 0
			fx_clipbrd.fx[0] = c
			fx_clipbrd.nfx = 1
			fx_clipbrd.cover = true
			n = 1
		}
	}
	if !fx_clipbrd.has_seg && n == 0 {
		fx_clipbrd = {}
		set_toast("Este clipe não tem ajustes")
		return false
	}
	clipbrd_kind = .Fx
	set_toast("Ajustes copiados — clique direito no outro clipe e Cole ajustes")
	return true
}

// copia UM clipe de efeito da faixa (Distorção / RGB): o colar cobre o vídeo-destino
copy_fx_clip :: proc(fi: int) -> bool {
	if fi < 0 || fi >= nfx { set_toast("Nenhum efeito selecionado"); return false }
	fx_clipbrd = {}
	e := fxsegs[fi]
	e.start = 0
	fx_clipbrd.fx[0] = e
	fx_clipbrd.nfx = 1
	fx_clipbrd.cover = true
	fx_clipbrd.src_track = fxsegs[fi].track
	clipbrd_kind = .Fx
	set_toast("Efeito copiado — clique direito no outro clipe e Cole ajustes")
	return true
}

apply_seg_fx :: proc(si: int) {
	if si < 0 || si >= nsegs || !fx_clipbrd.has_seg do return
	sg := &segs[si]
	a := fx_clipbrd.attr
	sg.scale = a.scale <= 0 ? 1 : a.scale
	sg.px = a.px; sg.py = a.py; sg.rot = a.rot
	sg.anim = a.anim
    sg.opacity = a.opacity
	sg.speed = a.speed <= 0 ? 1 : a.speed
	sg.crop_x = a.crop_x; sg.crop_y = a.crop_y; sg.crop_w = a.crop_w; sg.crop_h = a.crop_h
	sg.zoom_anim = a.zoom_anim
	sg.crop2_x = a.crop2_x; sg.crop2_y = a.crop2_y; sg.crop2_w = a.crop2_w; sg.crop2_h = a.crop2_h
	sg.mask = a.mask
	sg.vfin = a.vfin; sg.vfout = a.vfout; sg.trans = a.trans; sg.trans_mode = a.trans_mode
	sg.vol = a.vol == 0 ? 1 : a.vol
	sg.muted = a.muted; sg.fade_in = a.fade_in; sg.fade_out = a.fade_out
	sg.fx_bright = a.fx_bright; sg.fx_contrast = a.fx_contrast
	sg.fx_satur = a.fx_satur; sg.fx_look = a.fx_look
	sg.fx_vignette = a.fx_vignette; sg.fx_temp = a.fx_temp
	sg.bulge = a.bulge; sg.bulge_x = a.bulge_x; sg.bulge_y = a.bulge_y
	sg.bulge_r = a.bulge_r; sg.wobble = a.wobble; sg.wobble_speed = a.wobble_speed
	clamp_fades(sg)
	// velocidade não pode pedir mais fonte do que o destino tem
	c := seg_src(si)
	if !c.is_img && sg.speed > 0 {
		left := (c.dur - sg.in_off) / sg.speed
		if sg.dur > left + 0.001 do sg.dur = speed_fit_dur(si, left, left)
	}
}

// cola os efeitos do clipboard no clipe `si`. Retorna quantos clipes de efeito foram criados
// (-1 = recusou). A correção de cor/bulge é aplicada mesmo sem criar faixa.
paste_effects :: proc(si: int) -> int {
	if !fx_clipbrd_ok() { set_toast("Nenhum ajuste copiado ainda"); return -1 }
	if si < 0 || si >= nsegs || !seg_ready(si) do return -1
	if seg_audio_like(si) { set_toast("Ajustes só em clipes de vídeo"); return -1 }
	if track_locked[segs[si].track] { set_toast("Trilha bloqueada"); return -1 }
	if fx_clipbrd.has_seg do apply_seg_fx(si)
	sg := segs[si]
	placed := 0; skipped := 0
	for k in 0 ..< fx_clipbrd.nfx {
		e := fx_clipbrd.fx[k]
		start := fx_clipbrd.cover ? sg.start : sg.start + e.start
		dur := fx_clipbrd.cover ? sg.dur : e.dur
		start = max(0, start)
		if dur < 0.3 do dur = 0.3
		tr := fx_place_track(si, e.track, start, dur)
		if tr < 0 { skipped += 1; continue }
		e.dur = dur
		if add_fxseg_copy(e, start, tr) >= 0 do placed += 1
		else { skipped += 1; break }
	}
	if placed > 0 || fx_clipbrd.has_seg {
		if skipped > 0 && placed == 0 do set_toast("Ajustes colados — sem espaço p/ o efeito de faixa")
		else if skipped > 0 do set_toast(rl.TextFormat("Ajustes colados (%d sem espaço)", skipped))
		else do set_toast("Ajustes colados")
	} else if skipped > 0 {
		set_toast("Sem espaço livre p/ o efeito")
	}
	return placed
}

// cola os clipes de efeito no tempo `at` da trilha `tr` (vão vazio / Ctrl+V sem clipe).
// se houver um vídeo nesse ponto, aplica nele (cobre o destino).
paste_fx_at :: proc(tr: int, at: f32) -> int {
	if !fx_clipbrd_ok() { set_toast("Nenhum ajuste copiado ainda"); return -1 }
	if si := seg_on_track_at(tr, at); si >= 0 && !seg_audio_like(si) do return paste_effects(si)
	if fx_clipbrd.nfx == 0 {
		set_toast("Clique direito num clipe de vídeo p/ colar os ajustes")
		return -1
	}
	if is_audio_track(tr) { set_toast("Efeitos só em trilha de vídeo"); return -1 }
	if tr >= 0 && tr < MAXTRACKS && track_locked[tr] { set_toast("Trilha bloqueada"); return -1 }
	placed := 0
	for k in 0 ..< fx_clipbrd.nfx {
		e := fx_clipbrd.fx[k]
		start := max(0, at + (fx_clipbrd.cover ? 0 : e.start))
		dur := e.dur
		if dur < 0.3 do dur = 0.3
		tgt := tr
		if tgt < 0 || tgt >= g_nv || track_locked[tgt] || fx_busy(tgt, -1, start, dur) {
			tgt = -1
			for t in 0 ..< g_nv {
				if track_locked[t] || fx_busy(t, -1, start, dur) do continue
				tgt = t; break
			}
			if tgt < 0 do tgt = add_video_track()
			if tgt < 0 || fx_busy(tgt, -1, start, dur) {
				base := (tr >= 0 && tr < g_nv) ? tr : 0
				start = fx_free_start(base, -1, start, dur)
				tgt = base
			}
		}
		e.dur = dur
		if add_fxseg_copy(e, start, tgt) >= 0 do placed += 1
	}
	if placed > 0 do set_toast(placed == 1 ? "Efeito colado" : rl.TextFormat("%d efeitos colados", placed))
	else do set_toast("Sem espaço livre p/ o efeito")
	return placed
}

// cola nos marcados (grupo) ou só no `si`. Um toast só no fim.
paste_effects_targets :: proc(si: int) {
	if !fx_clipbrd_ok() { set_toast("Nenhum ajuste copiado ainda"); return }
	grp := si >= 0 && si < nsegs && seg_marks_count() > 1 && seg_marked[si]
	ok := 0
	if grp {
		for i in 0 ..< nsegs {
			if !seg_marked[i] || !seg_ready(i) || seg_audio_like(i) || track_locked[segs[i].track] do continue
			if paste_effects(i) >= 0 do ok += 1
		}
	} else if paste_effects(si) >= 0 {
		ok = 1
	}
	if ok > 1 do set_toast(rl.TextFormat("Ajustes colados em %d clipes", ok))
}

// copia o grupo marcado (se houver) ou o segmento selecionado; retorna quantos
copy_segs :: proc() -> int {
	n := 0
	if seg_marks_count() >= 1 {
		// 1 marcado também entra aqui: senão um clipe marcado + outro selecionado
		// copiava o selecionado (o grupo de 1 era ignorado)
		for i in 0 ..< nsegs do if seg_marked[i] && seg_ready(i) { seg_clipbrd[n] = segs[i]; n += 1 }
	} else if selected >= 0 && selected < nsegs && seg_ready(selected) {
		seg_clipbrd[0] = segs[selected]
		n = 1
	}
	if n > 0 {
		seg_clipbrd_n = n
		clipbrd_kind = .Segs
		if n == 1 do set_toast("Clipe copiado — Ctrl+V cola no playhead")
		else do set_toast(rl.TextFormat("%d clipes copiados — Ctrl+V cola no playhead", n))
	} else {
		set_toast("Selecione um clipe na timeline p/ copiar")
	}
	return n
}

// cola a área de transferência com o início do conjunto em `at` (cada clipe na
// sua trilha de origem; empurrado p/ a direita se invadir — nunca sobrepõe)
paste_segs :: proc(at: f32) {
	if seg_clipbrd_n == 0 { set_toast("Nada copiado ainda — Ctrl+C copia o clipe selecionado"); return }
	base := f32(1e30)
	for k in 0 ..< seg_clipbrd_n do base = min(base, seg_clipbrd[k].start)
	delta := at - base
	first := -1; pasted := 0; dead := 0; locked := 0
	for k in 0 ..< seg_clipbrd_n {
		it := seg_clipbrd[k]
		// a mídia-fonte pode ter sido removida do bin depois do copiar
		if it.src < 0 || it.src >= nclips || clips[it.src].closed || intrinsics.atomic_load(&clips[it.src].failed) { dead += 1; continue }
		// a trilha guardada no clipboard pode ter sido REMOVIDA depois do copiar (o clipboard
		// não entra no Snapshot de undo). Sem clampar, o segmento nascia com track >= g_nv:
		// track_row virava negativo (desenhado por cima da trilha do topo), o preview e o
		// export de VÍDEO iteram 0..<g_nv e o ignoravam, mas o laço de áudio pega todos —
		// o clipe saía do arquivo final só com o som.
		tr := is_audio_track(it.track) ? clamp(it.track, MAXV, MAXV + g_na - 1) : clamp(it.track, 0, g_nv - 1)
		if track_locked[tr] { locked += 1; continue }
		ni := add_seg(it.src, 0, it.in_off, it.dur, tr)
		if ni < 0 do break // timeline lotada (add_seg já avisou)
		s := it
		s.track = tr
		s.start = free_start(tr, ni, max(0, it.start + delta), it.dur)
		segs[ni] = s
		if first < 0 do first = ni
		pasted += 1
	}
	if pasted > 0 {
		seg_clear_marks()
		if pasted > 1 do for i in first ..< nsegs do seg_marked[i] = true // grupo colado já sai marcado (move junto)
		selected = first; sel_trans = -1; bin_sel = -1
		if pasted == 1 do set_toast("Clipe colado")
		else do set_toast(rl.TextFormat("%d clipes colados", pasted))
	} else if dead > 0 {
		set_toast("A mídia copiada foi removida do editor")
	} else if locked > 0 {
		set_toast("Trilha bloqueada")
	}
}

// recorta (copia + remove). Deixa o vão (sem ripple): recortar p/ colar em outro
// lugar não deve deslizar o resto da trilha.
cut_segs :: proc() {
	n := copy_segs()
	if n == 0 do return
	if seg_marks_count() > 1 {
		// só remove o que FOI copiado (seg_ready): um marcado com mídia ainda carregando
		// não entra no clipboard — removê-lo seria perdê-lo (não voltaria no Ctrl+V)
		for k := nsegs - 1; k >= 0; k -= 1 do if seg_marked[k] && seg_ready(k) do remove_seg(k, false)
		seg_clear_marks(); selected = -1
	} else if selected >= 0 && seg_ready(selected) {
		remove_seg(selected, false)
	}
	if n == 1 do set_toast("Clipe recortado — Ctrl+V cola no playhead")
	else do set_toast(rl.TextFormat("%d clipes recortados — Ctrl+V cola no playhead", n))
}

// duplica o selecionado (ou grupo) logo após o fim do conjunto, na mesma trilha
duplicate_segs :: proc() {
	if copy_segs() == 0 do return
	e := f32(0)
	for k in 0 ..< seg_clipbrd_n do e = max(e, seg_clipbrd[k].start + seg_clipbrd[k].dur)
	paste_segs(e)
}

// segmento que se comporta como ÁUDIO: mídia só-áudio (mp3/wav) OU áudio separado
// do vídeo (aonly). Preview/transform/efeitos/transições ignoram esses segmentos.
seg_audio_like :: proc(si: int) -> bool {
	return si >= 0 && si < nsegs && (seg_src(si).is_audio || segs[si].aonly)
}

// SEPARAR ÁUDIO (estilo NLE): cria um segmento só-áudio (aonly) numa trilha de
// áudio livre, em sincronia com o vídeo (mesmo start/in_off/dur/speed), move os
// fades/volume de áudio p/ ele e SILENCIA o vídeo original. Desfazível (só segs).
detach_audio :: proc(si: int) {
	if si < 0 || si >= nsegs || !seg_ready(si) do return
	sg := segs[si]
	c := seg_src(si)
	if sg.aonly || c.is_audio { set_toast("Este clipe já é só áudio"); return }
	if !c.has_audio { set_toast("Este clipe não tem áudio"); return }
	tr := -1
	for t in MAXV ..< MAXV + g_na { // 1ª trilha de áudio com espaço livre no trecho
		if track_locked[t] do continue
		if !overlaps_any(t, -1, sg.start, sg.dur) { tr = t; break }
	}
	if tr < 0 do tr = add_audio_track() // nenhuma livre: cria uma nova trilha de áudio embaixo
	if tr < 0 { set_toast("Sem espaço livre nas trilhas de áudio"); return }
	ni := add_seg(sg.src, sg.start, sg.in_off, sg.dur, tr)
	if ni < 0 do return
	na := &segs[ni]
	na.aonly = true
	na.vol = sg.vol; na.fade_in = sg.fade_in; na.fade_out = sg.fade_out
	na.speed = sg.speed <= 0 ? 1 : sg.speed
	segs[si].muted = true // o som agora vem do segmento separado
	segs[si].fade_in = 0; segs[si].fade_out = 0
	seg_clear_marks()
	selected = ni; sel_trans = -1; bin_sel = -1
	set_toast(rl.TextFormat("Áudio separado p/ a trilha A%d", tr - MAXV + 1))
}

segs_ready :: proc() -> int {
	n := 0
	for i in 0 ..< nsegs do if seg_ready(i) do n += 1
	return n
}

// segmentos cuja mídia ainda está IMPORTANDO (probe em curso). Mídia que FALHOU não conta:
// ela nunca vai ficar pronta e o usuário já viu o erro no bin, então esperar seria eterno.
// Usado para barrar o export: os laços de export_build_args pulam `!seg_ready(i)`, e o único
// aborto é "nenhum input" — com um segmento pronto no meio de dez importando, o export ia
// até 100% e entregava um arquivo com PRETO no lugar dos clipes que faltaram.
segs_importing :: proc() -> int {
	n := 0
	for i in 0 ..< nsegs do if !seg_ready(i) && !intrinsics.atomic_load(&clips[segs[i].src].failed) do n += 1
	return n
}

// vão = intervalo vazio numa trilha que tem pelo menos um clipe à direita.
// Só segmentos ocupam (efeito no meio NÃO parte o vão: o usuário quer colar VÍDEOS).
GAP_EPS :: f32(0.02)

find_gap_at :: proc(tr: int, t: f32) -> (ok: bool, t0, t1: f32) {
	tt := max(t, 0)
	left: f32 = 0
	right: f32 = 1e30
	for i in 0 ..< nsegs {
		if !seg_blocks(i) || segs[i].track != tr do continue
		s := segs[i].start
		e := s + segs[i].dur
		if tt >= s && tt < e do return false, 0, 0 // dentro de um clipe
		if e <= tt + 0.001 && e > left do left = e
		if s >= tt - 0.001 && s < right do right = s
	}
	if right >= 1e29 do return false, 0, 0 // nada à direita p/ puxar
	if right - left < GAP_EPS do return false, 0, 0
	return true, left, right
}

first_gap_on_track :: proc(tr: int) -> (ok: bool, t0, t1: f32) {
	earliest: f32 = 1e30
	has := false
	for i in 0 ..< nsegs {
		if !seg_blocks(i) || segs[i].track != tr do continue
		has = true
		if segs[i].start < earliest do earliest = segs[i].start
	}
	if !has do return false, 0, 0
	if earliest > GAP_EPS do return true, 0, earliest
	best0 := f32(1e30)
	found := false
	for i in 0 ..< nsegs {
		if !seg_blocks(i) || segs[i].track != tr do continue
		gok, g0, g1 := find_gap_at(tr, segs[i].start + segs[i].dur + 0.01)
		if gok && g0 < best0 { best0 = g0; t0 = g0; t1 = g1; found = true }
	}
	return found, t0, t1
}

track_has_gap :: proc(tr: int) -> bool {
	ok, _, _ := first_gap_on_track(tr)
	return ok
}

sel_gap_ok :: proc() -> bool {
	return selected < 0 && sel_gap_track >= 0 && sel_gap_t1 - sel_gap_t0 >= GAP_EPS
}

clear_sel_gap :: proc() { sel_gap_track = -1 }

select_gap :: proc(tr: int, t0, t1: f32) {
	sel_gap_track = tr
	sel_gap_t0 = t0
	sel_gap_t1 = t1
	selected = -1
	seg_clear_marks()
	sel_trans = -1
	fx_sel = -1
}

// se o vão selecionado sumiu (arrasto, undo, outro corte), descarta; senão atualiza as bordas.
sync_sel_gap :: proc() {
	if sel_gap_track < 0 do return
	mid := (sel_gap_t0 + sel_gap_t1) * 0.5
	ok, t0, t1 := find_gap_at(sel_gap_track, mid)
	if !ok { sel_gap_track = -1; return }
	sel_gap_t0 = t0
	sel_gap_t1 = t1
}

// fecha o vão [t0, t1) na trilha: tudo à direita desliza `t1-t0` p/ a esquerda (ripple do vazio).
close_gap :: proc(tr: int, t0, t1: f32, announce := true) -> bool {
	if tr < 0 do return false
	if track_locked[tr] { if announce do set_toast("Trilha bloqueada"); return false }
	gap := t1 - t0
	if gap < GAP_EPS do return false
	n := 0
	for k in 0 ..< nsegs {
		if segs[k].track == tr && segs[k].start >= t1 - 0.001 {
			segs[k].start -= gap
			n += 1
		}
	}
	// efeitos da trilha deslizam junto — senão o clipe aterrissa em cima deles
	for k in 0 ..< nfx {
		if fxsegs[k].track == tr && fxsegs[k].start >= t1 - 0.001 do fxsegs[k].start -= gap
	}
	if st.playhead >= t0 && st.playhead < t1 {
		st.playhead = t0
		seek_global(t0)
	}
	clear_sel_gap()
	if n == 0 do return false
	if announce do set_toast(rl.TextFormat("Vão fechado (−%.2f s)", f64(gap)))
	return true
}

close_sel_gap :: proc() -> bool {
	if !sel_gap_ok() do return false
	return close_gap(sel_gap_track, sel_gap_t0, sel_gap_t1)
}

// cola todos os clipes da trilha (fecha um vão de cada vez, da esquerda p/ a direita).
close_all_gaps :: proc(tr: int) -> int {
	if track_locked[tr] { set_toast("Trilha bloqueada"); return 0 }
	n := 0
	for _ in 0 ..< MAX_SEGS {
		ok, t0, t1 := first_gap_on_track(tr)
		if !ok do break
		if !close_gap(tr, t0, t1, false) do break
		n += 1
	}
	if n == 1 do set_toast("Vão fechado")
	else if n > 1 do set_toast(rl.TextFormat("%d vãos fechados", i32(n)))
	return n
}

// ---------- timeline magnética ----------
// Clipes (e efeitos) da mesma trilha ficam empilhados da esquerda, sem vãos.
// Arrastar REORDENA pela posição do mouse (ponto médio de cada ocupante);
// soltar do bin / "+" INSERE no ponto e empurra o resto.

MagOcc :: struct { start, dur: f32, si, fi: int }

// só a trilha principal (V1) é magnética. As de cima (sobreposição, efeitos) e as
// de áudio ficam livres mesmo com o ímã ligado — senão um efeito solto numa trilha
// vazia sempre ia parar no 0:00, sem como posicioná-lo.
mag_on :: proc(tr: int) -> bool { return magnetic && tr == 0 }

magnetic_collect :: proc(tr, skip_si, skip_fi: int) -> (occ: [MAX_SEGS + MAX_FX]MagOcc, n: int) {
	n = 0
	for i in 0 ..< nsegs {
		if i == skip_si || !seg_blocks(i) || segs[i].track != tr do continue
		occ[n] = MagOcc{ segs[i].start, segs[i].dur, i, -1 }
		n += 1
	}
	for k in 0 ..< nfx {
		if k == skip_fi || fxsegs[k].track != tr do continue
		occ[n] = MagOcc{ fxsegs[k].start, fxsegs[k].dur, -1, k }
		n += 1
	}
	// insertion sort por start (n ≤ 64+fx)
	for i in 1 ..< n {
		key := occ[i]
		j := i - 1
		for j >= 0 && occ[j].start > key.start {
			occ[j + 1] = occ[j]
			j -= 1
		}
		occ[j + 1] = key
	}
	return
}

magnetic_insert_index :: proc(occ: []MagOcc, n: int, t: f32) -> int {
	for i in 0 ..< n {
		if t < occ[i].start + occ[i].dur * 0.5 do return i
	}
	return n
}

magnetic_write_occ :: proc(o: MagOcc, start: f32) {
	if o.si >= 0 do segs[o.si].start = start
	if o.fi >= 0 do fxsegs[o.fi].start = start
}

// empacota a trilha. Se insert_dur > 0, reserva um vão de `insert_dur` na ordem
// definida por `t` (ponto médio) e devolve o start desse vão. insert_dur==0 só cola.
magnetic_pack :: proc(tr, skip_si, skip_fi: int, t, insert_dur: f32) -> f32 {
	occ, n := magnetic_collect(tr, skip_si, skip_fi)
	ins := insert_dur > 0.001 ? magnetic_insert_index(occ[:n], n, t) : n
	cursor: f32 = 0
	result: f32 = 0
	placed := insert_dur <= 0.001
	for i in 0 ..< n {
		if !placed && i == ins {
			result = cursor
			cursor += insert_dur
			placed = true
		}
		magnetic_write_occ(occ[i], cursor)
		cursor += occ[i].dur
	}
	if !placed do result = cursor
	return result
}

magnetic_move_seg :: proc(si, ntr: int, t: f32) {
	if si < 0 || si >= nsegs do return
	if ntr < 0 || ntr >= MAXTRACKS || track_locked[ntr] do return
	old := segs[si].track
	dur := segs[si].dur
	start := magnetic_pack(ntr, si, -1, t, dur)
	segs[si].start = start
	segs[si].track = ntr
	if old != ntr && mag_on(old) && !track_locked[old] do magnetic_pack(old, si, -1, 0, 0)
	snap_line = start
}

magnetic_move_fx :: proc(fi, ntr: int, t: f32) {
	if fi < 0 || fi >= nfx do return
	if ntr < 0 || ntr >= g_nv || track_locked[ntr] do return
	old := fxsegs[fi].track
	dur := fxsegs[fi].dur
	start := magnetic_pack(ntr, -1, fi, t, dur)
	fxsegs[fi].start = start
	fxsegs[fi].track = ntr
	if old != ntr && old >= 0 && mag_on(old) && !track_locked[old] do magnetic_pack(old, -1, fi, 0, 0)
	snap_line = start
}

// start (só leitura) onde um clipe novo de `dur` cairia na trilha, no tempo `t`.
magnetic_insert_start :: proc(tr, skip_si: int, t, dur: f32) -> f32 {
	occ, n := magnetic_collect(tr, skip_si, -1)
	ins := magnetic_insert_index(occ[:n], n, t)
	cursor: f32 = 0
	for i in 0 ..< n {
		if i == ins do return cursor
		cursor += occ[i].dur
	}
	return cursor
}

set_magnetic :: proc(on: bool) {
	magnetic = on
	if on {
		if !track_locked[0] do magnetic_pack(0, -1, -1, 0, 0) // só a V1 (ver mag_on)
		set_toast("Timeline magnética")
	} else {
		set_toast("Timeline livre")
	}
}

// tira UM segmento da timeline (a mídia continua no bin). Compacta o array, então
// conserta os índices globais que apontam para segmentos (deslocam ao remover).
// ripple=true (padrão) fecha o buraco; false deixa o vão (segurar Alt ao remover)
remove_seg :: proc(si: int, ripple := true, announce := true) {
	if si < 0 || si >= nsegs do return
	src := seg_src(si)
	if src.has_audio do rl.PauseMusicStream(src.music)
	name := src.name
	rs := segs[si].start // início e duração do removido, p/ o ripple
	rd := segs[si].dur
	rt := segs[si].track // ripple só desloca a MESMA trilha
	ph := st.playhead
	// após um corte (S), o playhead fica na borda: fim da esquerda = início da direita.
	// se apagamos a metade ESQUERDA com ripple, a direita desliza p/ `rs` e o frame que
	// estava sob o cursor ia junto — sem acompanhar, o cursor fica no fim da timeline
	// (parado no mesmo tempo global) e o play não tem o que mostrar.
	follow_cut := false
	if ripple && abs(ph - (rs + rd)) <= 0.02 {
		for k in 0 ..< nsegs {
			if k == si || segs[k].track != rt do continue
			if abs(segs[k].start - (rs + rd)) <= 0.02 { follow_cut = true; break }
		}
	}
	inside_removed := ph >= rs && ph < rs + rd - 0.001
	for k := si; k < nsegs - 1; k += 1 { segs[k] = segs[k + 1]; seg_marked[k] = seg_marked[k + 1] }
	seg_marked[nsegs - 1] = false // limpa o slot que sobra após a compactação
	nsegs -= 1
	fix :: proc(idx: ^int, removed: int) {
		if idx^ == removed do idx^ = -1
		else if idx^ > removed do idx^ -= 1
	}
	fix(&play_clip, si); fix(&selected, si); fix(&drag_clip, si); fix(&sel_trans, si)
	if ripple {
		// fecha o buraco — tudo à direita do removido NA MESMA TRILHA desliza `rd` p/ a esquerda
		for k in 0 ..< nsegs do if segs[k].track == rt && segs[k].start > rs + 0.001 do segs[k].start -= rd
		// os clipes de EFEITO da trilha deslizam junto — senão um segmento escorregava
		// p/ cima de um efeito (sobreposição que nenhum arrasto permite criar)
		for k in 0 ..< nfx do if fxsegs[k].track == rt && fxsegs[k].start > rs + 0.001 do fxsegs[k].start -= rd
		// o playhead é TEMPO GLOBAL, não por trilha: recuá-lo em todo ripple pulava o
		// conteúdo das outras trilhas (apagar 10s em V2 com o cursor em 30s em V1 jogava
		// p/ 20s). Só acompanha nos casos de borda de corte / interior do removido.
	}
	// cursor: no interior do apagado → início do buraco (ou da emenda após ripple).
	// na borda de um corte contíguo que ripplou → `rs` (mesmo frame, tempo novo).
	// nos demais casos mantém o tempo global (seek_global clampa se a timeline encolheu).
	if inside_removed || follow_cut do ph = rs
	st.playing = false
	seek_global(ph)
	if announce do set_toast(rl.TextFormat(ripple ? "%s removido" : "%s removido (deixou vão)", cs(name)))
}

alt_down :: proc() -> bool { return rl.IsKeyDown(.LEFT_ALT) || rl.IsKeyDown(.RIGHT_ALT) }

// divide o segmento `a` no tempo `t` (absoluto da timeline). true = cortou.
// a esquerda encurta até o corte; a direita vira um novo segmento da mesma fonte.
split_seg_at :: proc(a: int, t: f32) -> bool {
	if a < 0 || a >= nsegs do return false
	off := t - segs[a].start // ponto do corte, relativo ao início do segmento
	if off <= 0.05 || off >= segs[a].dur - 0.05 { set_toast("Muito perto da borda para dividir"); return false }
	// a fonte consumida pela metade esquerda é off*speed (off é tempo de timeline)
	ri := add_seg(segs[a].src, t, segs[a].in_off + off * seg_speed(a), segs[a].dur - off, segs[a].track)
	if ri < 0 do return false
	// as duas metades herdam volume/mudo; o fade-in fica na esquerda, o fade-out na
	// direita — a borda do corte (interna) não ganha fade
	segs[ri].vol = segs[a].vol; segs[ri].muted = segs[a].muted
	segs[ri].fade_in = 0; segs[ri].fade_out = segs[a].fade_out
	segs[ri].scale = segs[a].scale; segs[ri].px = segs[a].px; segs[ri].py = segs[a].py // transform herdado
	segs[ri].anim = segs[a].anim
    segs[ri].anim.offset += off
    segs[ri].motion = segs[a].motion; segs[ri].motion_n = segs[a].motion_n
    segs[ri].motion_offset = segs[a].motion_offset + off
	segs[ri].rot = segs[a].rot; segs[ri].opacity = segs[a].opacity; segs[ri].speed = segs[a].speed
		segs[ri].crop_x = segs[a].crop_x; segs[ri].crop_y = segs[a].crop_y // RECORTE herdado pelas 2 metades
		segs[ri].crop_w = segs[a].crop_w; segs[ri].crop_h = segs[a].crop_h // (senão a direita perdia o recorte)
		segs[ri].crop2_x = segs[a].crop2_x; segs[ri].crop2_y = segs[a].crop2_y // ZOOM ANIMADO herdado
		segs[ri].crop2_w = segs[a].crop2_w; segs[ri].crop2_h = segs[a].crop2_h
		segs[ri].zoom_anim = segs[a].zoom_anim
		if segs[a].zoom_anim { // remapeia p/ o movimento continuar CONTÍNUO no corte
			cx, cy, cw, ch := seg_crop_at(a, t) // região exatamente no ponto do corte
			segs[a].crop2_x = cx; segs[a].crop2_y = cy; segs[a].crop2_w = cw; segs[a].crop2_h = ch // esq termina aqui
			segs[ri].crop_x = cx; segs[ri].crop_y = cy; segs[ri].crop_w = cw; segs[ri].crop_h = ch // dir começa aqui
		}
		segs[ri].vfin = 0; segs[ri].vfout = segs[a].vfout // fade preto: entrada esq, saída dir
		// SÓ-ÁUDIO herdado: sem isto, dividir um "áudio separado" criava um segmento de
		// VÍDEO numa trilha de áudio (violava o invariante e cobria o preview inteiro)
		segs[ri].aonly = segs[a].aonly
		// efeitos por segmento herdados pelas 2 metades (cor, vinheta, bulge/wobble) —
		// senão a metade direita perdia a correção de cor/distorção no corte
		segs[ri].bulge = segs[a].bulge; segs[ri].bulge_x = segs[a].bulge_x
		segs[ri].bulge_y = segs[a].bulge_y; segs[ri].bulge_r = segs[a].bulge_r
		segs[ri].wobble = segs[a].wobble; segs[ri].wobble_speed = segs[a].wobble_speed
		segs[ri].fx_bright = segs[a].fx_bright; segs[ri].fx_contrast = segs[a].fx_contrast
		segs[ri].fx_satur = segs[a].fx_satur; segs[ri].fx_look = segs[a].fx_look
		segs[ri].cutout = segs[a].cutout
        segs[ri].mask = segs[a].mask
		segs[ri].fx_vignette = segs[a].fx_vignette; segs[ri].fx_temp = segs[a].fx_temp
	segs[a].dur = off
	segs[a].fade_out = 0; segs[a].vfout = 0 // o fade preto de saída foi p/ a metade da direita
	// as duas metades ficaram menores que o original: o fade herdado pode não caber mais
	clamp_fades(&segs[a]); clamp_fades(&segs[ri])
	return true
}

// divide TODOS os clipes que cruzam o playhead, em todas as trilhas (como qualquer NLE),
// pulando trilhas bloqueadas. (atalho: S). split_seg_at acrescenta a metade direita no fim do
// array, então iterar sobre o count ORIGINAL evita re-dividir os novos pedaços.
split_at_playhead :: proc() {
	n := 0
	orig := nsegs
	for i in 0 ..< orig {
		if !seg_ready(i) || track_locked[segs[i].track] do continue
		if st.playhead > segs[i].start + 0.05 && st.playhead < segs[i].start + segs[i].dur - 0.05 {
			if split_seg_at(i, st.playhead) do n += 1
		}
	}
	if n == 0 { set_toast("Nada sob o playhead para dividir"); return }
	bin_sel = -1
	set_toast(n == 1 ? "Clipe dividido" : rl.TextFormat("%d clipes divididos", n))
}

// encaixa o início do segmento nas bordas de outros segmentos DA MESMA TRILHA / início / playhead.
// moving = índice do segmento sendo movido (-1 quando é um item novo do bin).
snap_start :: proc(tr, moving: int, proposed: f32, dur: f32) -> f32 {
	thr := SNAP_PX / pps()
	result := proposed
	bestd := thr
	pts: [2 * MAX_SEGS + 2 * MAX_FX + 2]f32
	n := 0
	pts[n] = 0; n += 1
	pts[n] = st.playhead; n += 1
	// bordas de TODOS os clipes (qualquer trilha) — guia de alinhamento entre trilhas ao arrastar
	for i in 0 ..< nsegs {
		if i == moving || !seg_blocks(i) do continue // importando também encaixa (é obstáculo)
		pts[n] = segs[i].start; n += 1
		pts[n] = segs[i].start + segs[i].dur; n += 1
	}
	// efeitos também são parede: sem as bordas aqui o snap alinhava num ponto que
	// overlaps_any rejeitava em seguida (o clipe "recusava" a guia)
	for k in 0 ..< nfx {
		pts[n] = fxsegs[k].start; n += 1
		pts[n] = fxsegs[k].start + fxsegs[k].dur; n += 1
	}
	for k in 0 ..< n {
		p := pts[k]
		if d := math.abs(proposed - p);         d < bestd { bestd = d; result = p;       snap_line = p }
		if d := math.abs(proposed + dur - p);   d < bestd { bestd = d; result = p - dur; snap_line = p }
	}
	return max(0, result)
}

// encaixa UMA borda (aparo) nas bordas de todos os clipes / início / playhead — mesmos pontos
// do snap_start, mas para um ponto só (o snap_start move o bloco inteiro; aqui a outra borda
// fica parada). Acende a guia de alinhamento entre trilhas, igual ao mover.
snap_edge :: proc(moving: int, proposed: f32) -> f32 {
	thr := SNAP_PX / pps()
	result := proposed
	bestd := thr
	pts: [2 * MAX_SEGS + 2 * MAX_FX + 2]f32
	n := 0
	pts[n] = 0; n += 1
	pts[n] = st.playhead; n += 1
	for i in 0 ..< nsegs {
		if i == moving || !seg_blocks(i) do continue
		pts[n] = segs[i].start; n += 1
		pts[n] = segs[i].start + segs[i].dur; n += 1
	}
	for k in 0 ..< nfx {
		pts[n] = fxsegs[k].start; n += 1
		pts[n] = fxsegs[k].start + fxsegs[k].dur; n += 1
	}
	for k in 0 ..< n {
		p := pts[k]
		if d := math.abs(proposed - p); d < bestd { bestd = d; result = p; snap_line = p }
	}
	return result
}

// segmento de VÍDEO de topo que contém t (-1 se nenhum) — vence no preview e nos cliques.
// Ignora clipes só-áudio (não têm imagem); trilhas de áudio nunca aparecem no preview.
seg_at :: proc(t: f32) -> int {
	best := -1
	for i in 0 ..< nsegs {
		if !seg_ready(i) || seg_src(i).is_audio || segs[i].aonly do continue
		if segs[i].track < MAXV && track_hidden[segs[i].track] do continue // olho fechado: não vence o preview
		if t < segs[i].start || t >= segs[i].start + segs[i].dur do continue
		if best < 0 || segs[i].track > segs[best].track do best = i
	}
	return best
}

// segmento que dá o RELÓGIO de áudio (master) em t: prefere áudio de trilha de VÍDEO
// (o "principal"); só cai numa trilha de áudio se não houver áudio de vídeo na região.
// Assim a música (trilha de áudio) toca como SECUNDÁRIO (mix) sem roubar o relógio.
audio_seg_at :: proc(t: f32) -> int {
	best := -1
	for i in 0 ..< nsegs {
		if !seg_ready(i) || t < segs[i].start || t >= segs[i].start + segs[i].dur do continue
		if !seg_src(i).src_audio || segs[i].muted || track_muted[segs[i].track] do continue
		if is_audio_track(segs[i].track) do continue // trilha de áudio = secundário, não master
		if best < 0 || segs[i].track > segs[best].track do best = i
	}
	if best >= 0 do return best
	// nenhum áudio de vídeo: aí sim uma trilha de áudio vira o relógio (timeline só-música)
	for i in 0 ..< nsegs {
		if !seg_ready(i) || t < segs[i].start || t >= segs[i].start + segs[i].dur do continue
		if !seg_src(i).src_audio || segs[i].muted || track_muted[segs[i].track] || !is_audio_track(segs[i].track) do continue
		if best < 0 || segs[i].track > segs[best].track do best = i
	}
	return best
}

// segmento na trilha `t` que contém o tempo `time` (-1 se nenhum)
seg_on_track_at :: proc(t: int, time: f32) -> int {
	for i in 0 ..< nsegs {
		if seg_ready(i) && segs[i].track == t && time >= segs[i].start && time < segs[i].start + segs[i].dur do return i
	}
	return -1
}

// clipe de SAÍDA de uma transição do segmento bi = o adjacente que termina onde bi começa
// (mesma trilha). -1 se bi começa "solto" (sem clipe encostado à esquerda) -> sem transição.
trans_prev :: proc(bi: int) -> int {
	if bi < 0 || bi >= nsegs do return -1
	for i in 0 ..< nsegs {
		if i == bi || !seg_ready(i) || segs[i].track != segs[bi].track do continue
		if math.abs((segs[i].start + segs[i].dur) - segs[bi].start) < 0.02 do return i // A termina onde B começa
	}
	return -1
}

// duração máxima de transição p/ o segmento bi (modelo CENTRADO no corte: metade `D/2`
// em cada clipe). NÃO exige mais handle (folga na fonte): quando um lado não tem footage
// além da borda, o preview/export CONGELAM o frame da borda durante a mistura (o efeito se
// vira sozinho). Limitado só pela duração dos 2 clipes e um teto de 1.5s por lado (D=3s).
// segmento colado à DIREITA de ai na mesma trilha (o dono da transição do outro corte de ai)
trans_next :: proc(ai: int) -> int {
	if ai < 0 || ai >= nsegs do return -1
	for i in 0 ..< nsegs {
		if i == ai || !seg_ready(i) || segs[i].track != segs[ai].track do continue
		if math.abs(segs[i].start - (segs[ai].start + segs[ai].dur)) < 0.02 do return i
	}
	return -1
}
// metade da transição do corte de `i`, sem passar pelo seg_trans de propósito: ele chamaria
// trans_max de volta e um corte pediria o do outro em recursão infinita. Mas o campo cru
// SOZINHO não serve: `.trans` não é zerado quando o vizinho da esquerda some, então um corte
// que já não existe continuava cobrando espaço e encolhia (ou apagava) o dissolver do corte
// seguinte. Aqui exige o corte existir e aplica os tetos que dependem só de `i` — os do
// vizinho ficam de fora, que é justamente o que evita a recursão.
trans_half_raw :: proc(i: int) -> f32 {
	if i < 0 || i >= nsegs || segs[i].trans <= 0.001 || seg_speed(i) != 1 do return 0
	if trans_prev(i) < 0 do return 0 // sem clipe à esquerda não há corte: não gasta nada
	return min(segs[i].trans/2, segs[i].dur, f32(1.5))
}
trans_max :: proc(bi: int) -> f32 {
	a := trans_prev(bi)
	if a < 0 do return 0
	if seg_speed(a) != 1 || seg_speed(bi) != 1 do return 0 // v1: dissolver não combina com velocidade alterada
	half := min(segs[a].dur, segs[bi].dur, f32(1.5)) // teto de 1.5s por lado; cabe no clipe mais curto
	// a janela é CENTRADA no corte, então a metade que entra em cada clipe divide espaço com
	// a metade da transição do OUTRO corte dele. Sem descontar, dois cortes seguidos com
	// dissolver (clipe do meio com menos de 1s, o padrão D=1s já basta) sobrepunham as
	// janelas dentro dele — e o trans_overlap só devolve UMA janela por instante, então o
	// clipe do meio sumia do preview.
	half = min(half, segs[a].dur - trans_half_raw(a), segs[bi].dur - trans_half_raw(trans_next(bi)))
	return max(0, half * 2)
}
// transição válida do segmento bi (clampada). 0 se speed!=1 (v1 não combina os dois).
seg_trans :: proc(bi: int) -> f32 {
	if segs[bi].trans <= 0.001 || seg_speed(bi) != 1 do return 0
	return clamp(segs[bi].trans, 0, trans_max(bi))
}

// true se a transição válida de bi é o dissolve orgânico (custom no corte).
seg_ghost :: proc(bi: int) -> bool {
	return seg_trans(bi) > 0.01 && segs[bi].trans_mode == TRANS_GHOST
}
// overlay persistente: o clipe (em trilha de cima) entra à direita sobre o B-roll.
seg_ghost_overlay :: proc(bi: int) -> bool {
	return segs[bi].trans_mode == TRANS_GHOST && segs[bi].trans <= 0.01
}

// explica POR QUE o dissolver foi recusado no corte de bi (só sobra motivo estrutural agora
// que a folga deixou de ser exigida: sem clipe adjacente, velocidade alterada, ou dur zero).
trans_deny_toast :: proc(bi: int) {
	a := trans_prev(bi)
	if a < 0 { set_toast("Encoste este clipe em outro na mesma trilha p/ a transição"); return }
	if seg_speed(a) != 1 || seg_speed(bi) != 1 { set_toast("Transição não combina com velocidade alterada"); return }
	set_toast("Clipes muito curtos p/ a transição")
}

// atualiza a textura de CADA trilha de vídeo sob o playhead (compositing multi-trilha):
// cada fonte decodifica seu frame; draw_preview desenha todas com seus transforms.
show_playhead_frame :: proc() {
	pt := prof_beg(.Video); defer prof_end(.Video, pt)
	vt := view_t() // no fim da timeline, o último frame em vez de nada
	for t in 0 ..< g_nv {
		if track_hidden[t] do continue // trilha oculta: não decodifica (não aparece)
		// transição centrada no corte: decodifica AMBOS os clipes no seu tempo de fonte
		// (o que SAI passa do out-point = pós-roll; o que ENTRA fica antes de in_off =
		// pré-roll). Quando não há footage sobrando, o clamp CONGELA o frame da borda —
		// o efeito funciona sem exigir aparo. Instantâneo p/ cache; streaming é aproximado.
		tb := trans_overlap(t, vt)
		if tb >= 0 {
			a := trans_prev(tb)
			frz :: proc(c: ^Clip, sec: f32) { clip_frame(c, clamp(sec, 0, max(0, c.dur - 1.0/cfps_of(c)))) }
			// STREAMING também decodifica (clip_frame lida com respawn/EOF): o que ENTRA
			// respawna no início do overlap, quando a camada dele ainda é transparente —
			// o hitch fica invisível e ele chega pronto no fim (antes congelava um frame
			// velho durante o crossfade e ainda respawnava DEPOIS da transição).
			// Guardas de textura (1 textura não serve 2 tempos — era o pisca):
			//  - mesma fonte nos 2 lados (dissolve num corte interno): só o que ENTRA
			//    decodifica; num corte contíguo os tempos são idênticos, sem perda.
			//  - fonte de trilha mais BAIXA sob o playhead (seg_is_dup): o dono decide.
			if a >= 0 && segs[a].src != segs[tb].src && !seg_is_dup(a) {
				frz(seg_src(a), segs[a].in_off + (vt - segs[a].start))
			}
			if !seg_is_dup(tb) do frz(seg_src(tb), segs[tb].in_off + (vt - segs[tb].start))
		} else {
			i := seg_on_track_at(t, vt)
			if i >= 0 {
				// mesma fonte já decodificando numa trilha mais baixa: este seg usa a
				// vista dup (textura própria) — 1 clipe não serve 2 tempos ao mesmo tempo
				if seg_is_dup(i) do dup_frame(i, seg_local(i, vt))
				else do clip_frame(seg_src(i), seg_local(i, vt))
			}
		}
	}
}

// preview DURANTE o arrasto do playhead / barra do player. `show_playhead_frame` não
// roda nesse gesto (o decode ao vivo brigaria com o worker), então isto é quem manda
// a imagem acompanhar o cursor:
//   • cache (clipes curtos): frame exato da RAM em TODAS as trilhas visíveis — não
//     só no topo. Sem isto, um título/legenda em V2 fazia `view_seg()` devolver o
//     texto e o vídeo debaixo ficava CONGELADO o arrasto inteiro.
//   • streaming (clipes longos): um pedido ao worker (um canal só). Escolhe a camada
//     mais ATRASADA do cursor — overlay nítido + base a 30s não deixa a base para trás.
// Texto / imagem / vista dup não pedem decode (já têm o próprio caminho).
scrub_at_playhead :: proc() {
	vt := view_t()
	req_c := -1
	req_t: f32
	best := f32(-1)
	for t := g_nv - 1; t >= 0; t -= 1 { // topo → base (empate de atraso: fica o de cima)
		if track_hidden[t] do continue
		i := seg_on_track_at(t, vt)
		if i < 0 || segs[i].aonly || seg_is_dup(i) do continue
		src := seg_src(i)
		if src.is_text || src.is_audio || src.is_img do continue
		local := seg_local(i, vt)
		if !src.streaming {
			clip_show(src, int(local * cfps_of(src)))
			continue
		}
		err := abs(local - src.tex_t)
		if req_c < 0 || err > best {
			req_c = segs[i].src
			req_t = local
			best = err
		}
	}
	if req_c >= 0 {
		// publica os dados antes do identificador atômico que acorda o worker
		scrub_req_t = req_t
		intrinsics.atomic_store(&scrub_req_c, req_c)
	}
}

// linha (de cima p/ baixo) do lane da trilha `t`, contando só as VISÍVEIS: vídeo em cima
// (V-topo..V1, invertido), áudio embaixo (A1..A_n). Vídeo t ocupa a linha (g_nv-1-t); áudio
// (índice MAXV+a) ocupa a linha (g_nv+a).
track_row :: proc(t: int) -> int { return t < MAXV ? (g_nv - 1 - t) : (g_nv + (t - MAXV)) }
// trilha destino ao mover `t` por `dr` LINHAS na tela (dr > 0 = para baixo). Os dois espaços
// de índice têm orientações OPOSTAS: no vídeo track_row é g_nv-1-t (índice maior = linha mais
// ALTA), no áudio é g_nv+(t-MAXV) (índice maior = linha mais BAIXA). Somar o mesmo delta de
// ÍNDICE nos dois — o que o arrasto em grupo fazia — descia o vídeo e SUBIA o áudio no mesmo
// gesto. Não clampa: quem chama decide se o destino cabe (in_range).
track_shift_rows :: proc(t, dr: int) -> int { return is_audio_track(t) ? t + dr : t - dr }
// y do topo da trilha: soma as alturas das linhas ACIMA (alturas são por trilha, não uniformes)
track_y :: proc(t: int) -> f32 {
	y := g_lanes_top
	row := track_row(t)
	for r in 0 ..< row do y += th(track_of_row(r)) + g_track_gap
	return y
}
// trilha sob a coordenada y (usado no drop/arraste vertical). Percorre acumulando as alturas;
// fora da faixa clampa na 1ª/última linha (mesmo comportamento do clamp antigo).
track_at_y :: proc(y: f32) -> int {
	nrows := g_nv + g_na
	yy := g_lanes_top
	for r in 0 ..< nrows {
		h := th(track_of_row(r)) + g_track_gap
		if y < yy + h do return track_of_row(r)
		yy += h
	}
	return track_of_row(nrows - 1)
}
// ajusta a trilha alvo ao TIPO da mídia: áudio só em trilha de áudio; vídeo/imagem só em vídeo
track_for_media :: proc(src, t: int) -> int {
	if clips[src].is_audio do return is_audio_track(t) ? t : MAXV // A1 se largou no vídeo
	return is_audio_track(t) ? 0 : t                                 // V1 se largou no áudio
}
// idem, mas por SEGMENTO: um seg só-áudio (áudio separado de vídeo) fica preso às
// trilhas de áudio mesmo com fonte de vídeo
track_for_seg :: proc(si, t: int) -> int {
	if si >= 0 && si < nsegs && segs[si].aonly do return is_audio_track(t) ? t : MAXV
	return track_for_media(segs[si].src, t)
}

// segmento a exibir no preview (topo sob o playhead; -1 = vazio -> preto)
// tempo usado para MOSTRAR o quadro. Um segmento cobre [start, start+dur), então no
// FIM exato da timeline o playhead não está DENTRO de nenhum: nem o decode nem a
// composição achavam o que exibir e o preview ficava PRETO em vez de segurar o último
// frame (como fazem os NLEs). Recua um fio só para exibição — o playhead e o timecode
// continuam no fim de verdade. Vãos no MEIO da timeline seguem pretos, como devem.
VIEW_EPS :: f32(0.001)
view_t :: proc() -> f32 {
	td := timeline_dur()
	return (td > 0 && st.playhead >= td) ? max(0, td - VIEW_EPS) : st.playhead
}
view_seg :: proc() -> int { return seg_at(view_t()) } // view_t: no fim da timeline, o último quadro (não -1)
// mídia-fonte sob o playhead (-1 = nenhuma) — usada p/ destacar no bin
view_src :: proc() -> int { a := view_seg(); return a >= 0 ? segs[a].src : -1 }
// velocidade efetiva do segmento (0 no zero-value = 1). dur é timeline; a fonte
// consumida é dur*speed, então o mapa timeline->fonte multiplica o delta por speed.
seg_speed :: proc(si: int) -> f32 { s := segs[si].speed; return s <= 0 ? 1 : s }
// rótulo curto da velocidade p/ a timeline: 2x, 1.5x, 0.25x (sem zeros à toa)
speed_label :: proc(sp: f32) -> cstring {
	if abs(sp - math.round(sp))         < 0.005 do return fmt.ctprintf("%.0fx", f64(sp))
	if abs(sp*10 - math.round(sp*10))   < 0.05  do return fmt.ctprintf("%.1fx", f64(sp))
	return fmt.ctprintf("%.2fx", f64(sp))
}
// cor do indicador de velocidade: âmbar = acelerado, azul = câmera lenta
speed_color :: proc(sp: f32) -> rl.Color {
	return sp > 1 ? rl.Color{ 248, 176, 84, 255 } : rl.Color{ 122, 186, 248, 255 }
}
// região de recorte do segmento (frações [0,1] da fonte a MANTER). Sem recorte = quadro
// inteiro (0,0,1,1). Clampa p/ ficar dentro do quadro e com tamanho mínimo.
// normaliza uma região crua (frações) p/ valores válidos; zero-value = quadro inteiro
crop_norm :: proc(cx, cy, cw, ch: f32) -> (x, y, w, h: f32) {
	if cw <= 0.001 || ch <= 0.001 do return 0, 0, 1, 1
	w = clamp(cw, 0.05, 1); h = clamp(ch, 0.05, 1)
	x = clamp(cx, 0, 1 - w); y = clamp(cy, 0, 1 - h)
	return
}
seg_crop :: proc(si: int) -> (x, y, w, h: f32) {
	s := segs[si]
	return crop_norm(s.crop_x, s.crop_y, s.crop_w, s.crop_h)
}
// região de recorte EFETIVA no tempo `t` (absoluto): estática = seg_crop; com zoom_anim,
// interpola crop_* -> crop2_* pelo tempo local do clipe (easing smoothstep = movimento suave).
seg_crop_at :: proc(si: int, t: f32) -> (x, y, w, h: f32) {
	s := segs[si]
	if !s.zoom_anim do return seg_crop(si)
	ax, ay, aw, ah := crop_norm(s.crop_x,  s.crop_y,  s.crop_w,  s.crop_h)
	bx, by, bw, bh := crop_norm(s.crop2_x, s.crop2_y, s.crop2_w, s.crop2_h)
	f := clamp((t - s.start) / max(s.dur, 0.0001), 0, 1)
	f = f*f*(3 - 2*f)
	return ax+(bx-ax)*f, ay+(by-ay)*f, aw+(bw-aw)*f, ah+(bh-ah)*f
}
seg_cropped :: proc(si: int) -> bool { return segs[si].crop_w > 0.001 && segs[si].crop_h > 0.001 && (segs[si].crop_w < 0.999 || segs[si].crop_h < 0.999) }
crop_mode: bool     // modo de recorte ativo (mostra a moldura no preview p/ ajustar)
crop_drag: int = -1 // alça de crop em arrasto: 0..7 cantos/bordas, 8 = mover a região (-1 = nenhum)
crop_grab: rl.Vector2 // offset (frações) entre o mouse e o canto da região ao começar a mover
// liga/desliga o modo recorte SEMPRE por aqui: o único ponto que soltava o crop_drag era o
// IsMouseButtonReleased no fim do draw_crop_editor, que deixa de rodar assim que o modo cai.
// Sair com o botão pressionado (ESC, "Concluir", seleção inválida) deixava a alça pendurada,
// e na próxima entrada o editor continuava o arrasto de onde o cursor estivesse.
set_crop_mode :: proc(on: bool) { crop_mode = on; crop_drag = -1; crop_grab = {} }

// ponto de SAÍDA na fonte (onde o segmento termina de consumir a mídia)
seg_src_out :: proc(si: int) -> f32 { return segs[si].in_off + segs[si].dur * seg_speed(si) }

// tempo dentro da FONTE correspondente ao tempo `t` da timeline no segmento `si`
seg_local :: proc(si: int, t: f32) -> f32 {
	return clamp((t - segs[si].start) * seg_speed(si) + segs[si].in_off, 0, seg_src(si).dur)
}

// segmento que continua `a` sem emenda: mesma fonte, colado na timeline E contíguo
// na fonte (é o caso de um corte simples L|R). Nesse caso o áudio da fonte já está
// tocando exatamente na posição certa, então dá pra passar o bastão sem parar/seek.
next_contiguous_seg :: proc(a: int) -> int {
	out_src := seg_src_out(a)               // posição na fonte onde `a` termina
	out_tl  := segs[a].start  + segs[a].dur // posição na timeline onde `a` termina
	for i in 0 ..< nsegs {
		if i == a || !seg_ready(i) || segs[i].src != segs[a].src || segs[i].track != segs[a].track do continue
		if math.abs(seg_speed(i) - seg_speed(a)) > 0.001 do continue // velocidades diferentes não emendam
		if math.abs(segs[i].in_off - out_src) < 0.02 && math.abs(segs[i].start - out_tl) < 0.02 do return i
	}
	return -1
}

// fim (na FONTE) da cadeia de segmentos contíguos a partir de `a`. Cortes internos
// de um mesmo clipe formam uma cadeia; para o playback são invisíveis — o áudio da
// fonte só "termina" no fim da cadeia inteira, nunca num corte interno.
seg_run_end :: proc(a: int) -> f32 { return seg_src_out(seg_run_last(a)) }

// último segmento da cadeia contígua a partir de `a` (o próprio `a` se ela não continua)
seg_run_last :: proc(a: int) -> int {
	cur := a
	for _ in 0 ..< nsegs { // limite = nº de segmentos (nunca entra em laço)
		nx := next_contiguous_seg(cur)
		if nx < 0 do break
		cur = nx
	}
	return cur
}

// ---------- undo/redo ----------
snap_now :: proc() -> Snapshot {
	s: Snapshot
	s.segs = make([]Seg,nsegs); copy(s.segs,segs[:nsegs]); s.nsegs = nsegs
    s.w, s.h, s.keep_resolution = proj_w, proj_h, keep_resolution
    s.ar_auto = ar_auto
    s.fxsegs = make([]FxSeg,nfx); copy(s.fxsegs,fxsegs[:nfx]); s.nfx = nfx; s.nv = g_nv; s.na = g_na
	s.muted = track_muted; s.locked = track_locked; s.hidden = track_hidden
	s.texts = text_history_capture()
	return s
}
snap_apply :: proc(s: Snapshot) {
	set_proj_res(s.w, s.h)
	keep_resolution = s.keep_resolution
	ar_auto = s.ar_auto
	segs = {}; copy(segs[:],s.segs); nsegs = s.nsegs
    fxsegs = {}; copy(fxsegs[:],s.fxsegs); nfx = s.nfx; g_nv = s.nv; g_na = s.na
	track_muted = s.muted; track_locked = s.locked; track_hidden = s.hidden
	text_history_apply(s.texts[:])
}
snap_eq :: proc(s: Snapshot) -> bool {
	if s.w != proj_w || s.h != proj_h || s.keep_resolution != keep_resolution || s.ar_auto != ar_auto do return false
	if s.nsegs != nsegs || s.nfx != nfx || s.nv != g_nv || s.na != g_na do return false
	for i in 0 ..< nsegs do if segs[i] != s.segs[i] do return false // Seg é comparável (sem ponteiros)
	for i in 0 ..< nfx   do if fxsegs[i] != s.fxsegs[i] do return false
	if s.muted != track_muted || s.locked != track_locked || s.hidden != track_hidden do return false
	return text_history_matches(s.texts[:])
}
snap_free :: proc(s: ^Snapshot) { text_history_free(&s.texts); delete(s.segs); delete(s.fxsegs); s^ = {} }
clear_history_stack :: proc(stack: ^[MAX_UNDO]Snapshot, top: ^int) {
	for i in 0 ..< top^ do snap_free(&stack[i])
	top^ = 0
}
history_clear :: proc() {
	clear_history_stack(&undo_stack, &undo_top)
	clear_history_stack(&redo_stack, &redo_top)
	snap_free(&committed); committed_ok = false
}
// `s` é transferido: o chamador não pode liberar nem reutilizar seus textos.
push_stack :: proc(stack: ^[MAX_UNDO]Snapshot, top: ^int, s: Snapshot) {
	if top^ >= MAX_UNDO {
		snap_free(&stack[0])
		for i in 0 ..< MAX_UNDO - 1 do stack[i] = stack[i + 1]
		stack[MAX_UNDO - 1] = {}; top^ = MAX_UNDO - 1
	}
	stack[top^] = s; top^ += 1
}
// Redefine baseline sem criar entrada (ex.: abrir/remover mídia).
history_baseline :: proc() {
	snap_free(&committed)
	committed = snap_now(); committed_ok = true
}

// há uma interação em curso cujo resultado ainda NÃO virou passo de undo? Enquanto for true
// o histórico fica congelado: nem grava (senão um arrasto empilha um snapshot por frame e o
// MAX_UNDO joga fora o histórico real) nem desfaz (o do_undo mandaria o estado do MEIO do
// arrasto p/ o redo e o `committed` sumiria dos dois lados).
// O recorte do preview entra aqui porque NÃO passa por st.drag: escreve sg.crop_* direto. A
// condição espelha a de escrita do draw_crop_editor, então um crop_drag pendurado se resolve
// no primeiro frame com o botão solto — nunca trava o histórico para sempre.
edit_in_progress :: proc() -> bool {
	if txt_edit || (modal == .Caps && cue_focus) do return true
	if preview_nudging do return true
	if st.drag != .None || ui_slider_active != -1 || player_seek_drag || bin_drag >= 0 do return true
	return crop_drag >= 0 && rl.IsMouseButtonDown(.LEFT)
}
// chamado todo frame (fim do update): se segs mudou E não há interação em curso, grava
history_tick :: proc() {
	if !committed_ok { history_baseline(); return }
	if edit_in_progress() do return
	if !snap_eq(committed) {
		push_stack(&undo_stack, &undo_top, committed) // transfere ownership
		committed = {}
		clear_history_stack(&redo_stack, &redo_top)
		committed = snap_now()
		dirty = true                                   // edição não salva
	}
}
restore_after :: proc() { // conserta índices e o preview após aplicar um snapshot
	if selected >= nsegs do selected = -1
	if sel_trans >= nsegs do sel_trans = -1
	clear_sel_gap()
	seg_clear_marks() // índices do snapshot não batem com as marcas antigas
	fx_clear_marks()
	if fx_sel >= nfx do fx_sel = -1
	drag_clip = -1; play_clip = -1; st.playing = false; st.drag = .None
	history_baseline()
	txt_edit = false; cue_edit_reset()
	if modal == .Caps && (caps_edit_si < 0 || caps_edit_si >= nsegs || !seg_src(caps_edit_si).is_caps) {
		caps_edit_si = -1; modal = .None
	}
	dirty = true // desfazer/refazer também deixa o documento diferente do salvo
	seek_global(clamp(st.playhead, 0, timeline_dur()))
}
do_undo :: proc() {
	// no meio de um arrasto o `committed` (a última edição CONCLUÍDA) ainda não foi
	// empilhado — o history_tick está congelado. Desfazer aqui mandava o estado do meio do
	// arrasto p/ o redo e aplicava o passo ANTERIOR ao committed: a edição concluída sumia
	// do undo e do redo. Ignora até a interação assentar.
	history_finish_text_edit()
	if edit_in_progress() do return
	history_tick() // inclui mudanças do último draw ainda não assentadas
	if undo_top == 0 { set_toast("Nada para desfazer"); return }
	push_stack(&redo_stack, &redo_top, snap_now()) // estado atual vai p/ o redo
	undo_top -= 1
	snap_apply(undo_stack[undo_top])
	snap_free(&undo_stack[undo_top])
	restore_after()
	set_toast("Desfazer")
}
do_redo :: proc() {
	history_finish_text_edit()
	if edit_in_progress() do return // idem do_undo
	history_tick()
	if redo_top == 0 { set_toast("Nada para refazer"); return }
	push_stack(&undo_stack, &undo_top, snap_now())
	redo_top -= 1
	snap_apply(redo_stack[redo_top])
	snap_free(&redo_stack[redo_top])
	restore_after()
	set_toast("Refazer")
}

// duplo-clique num clipe: se o playhead NÃO está sobre ele, vai para o início.
// já em cima (inclusive no frame inicial) = não mexe — o usuário está vendo o clipe.
seek_to_seg_if_outside :: proc(si: int) {
	if si < 0 || si >= nsegs || !seg_ready(si) do return
	sg := segs[si]
	if st.playhead >= sg.start && st.playhead < sg.start + sg.dur do return
	seek_global(sg.start)
}

// reposiciona a timeline inteira para o tempo t (seek instantâneo)
seek_global :: proc(t: f32) {
	tt := clamp(t, 0, timeline_dur())
	st.playhead = tt
	hush_all_music() // Stop (não Pause): sem isso o buffer velho cobre o seek
	show_playhead_frame() // vídeo: frame da trilha de topo sob o playhead
	a := audio_seg_at(tt)  // áudio: relógio do topo COM áudio não-mudo
	seek_rearm_si = -1
	if a < 0 do return // sem áudio na região (vazio ou só vídeo): nada a adquirir
	local := seg_local(a, tt)
	src := seg_src(a)
	// mesmo pausado, já garante o áudio da região: adota a parte pronta ou o chunk
	// no bolso, senão encomenda um chunk — quando der play, o som está lá
	if src.has_audio && !try_part_open(src, local) && !try_chunk_open(src, local) do chunk_request(src, local)
	// velocidade != 1 NÃO pode ser relógio: o som vem do WAV pré-renderizado (spv, tom
	// preservado) e o laço de playback já força play_clip = -1 nesse caso. Adquirir aqui
	// recarregava o OGG e dava Resume no tom ORIGINAL — um estalo a cada seek, pausado só
	// no frame seguinte.
	// Play só no PRÓXIMO frame (audio_hush_cooling): Stop+Play no mesmo instante
	// deixava o sub-buffer velho somando com o ponto novo.
	if st.playing && src.has_audio && seg_speed(a) == 1 {
		seek_rearm_si = a
		seek_rearm_loc = local
	}
}
