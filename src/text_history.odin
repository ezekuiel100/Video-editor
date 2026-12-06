package main

import "core:strings"
import rl "vendor:raylib"

// Somente dados editáveis de texto: nunca copiar Clip (threads, áudio e texturas).
// Cada estado é dono das suas strings/falas, independente do documento e das pilhas.
Text_History_Style :: struct {
	src, aid: int,
	is_caps: bool,
	dur, size: f32,
	color: rl.Color,
	font: int,
	preset: CapPreset,
	stroke, box: f32,
	box_color: rl.Color,
	upper: bool,
}
Text_History_State :: struct {
	style: Text_History_Style,
	text: string,
	cues: [dynamic]CapCue,
}

text_history_style :: proc(src: int) -> Text_History_Style {
	c := &clips[src]
	return {src, c.aid, c.is_caps, c.dur, c.text_size, c.text_color, c.text_font,
		c.cap_preset, c.cap_stroke, c.cap_box, c.cap_box_col, c.cap_upper}
}

text_history_capture :: proc() -> (out: [dynamic]Text_History_State) {
	for i in 0 ..< nclips {
		c := &clips[i]
		if !c.is_text || c.closed do continue
		s := Text_History_State{style = text_history_style(i), text = strings.clone(c.text)}
		for q in c.caps do append(&s.cues, CapCue{q.t0, q.t1, strings.clone(q.text)})
		append(&out, s)
	}
	return
}

text_history_free :: proc(states: ^[dynamic]Text_History_State) {
	for s in states^ {
		delete(s.text)
		for q in s.cues do delete(q.text)
		delete(s.cues)
	}
	delete(states^); states^ = nil
}

text_history_matches :: proc(states: []Text_History_State) -> bool {
	// O bin não é desfazível: fontes criadas depois do snapshot podem continuar nele
	// ao desfazer sua colocação. Compara só fontes capturadas, sempre pela identidade.
	for s in states {
		i := s.style.src
		if i < 0 || i >= nclips do return false
		c := &clips[i]
		if !c.is_text || c.closed || text_history_style(i) != s.style || c.text != s.text do return false
		if len(c.caps) != len(s.cues) do return false
		for q, k in s.cues do if c.caps[k] != q do return false
	}
	return true
}

text_history_apply :: proc(states: []Text_History_State) {
	for s in states {
		v := s.style
		if v.src < 0 || v.src >= nclips do continue
		c := &clips[v.src]
		// Remover mídia limpa o histórico; a identidade ainda protege slots reciclados.
		if c.closed || !c.is_text || c.aid != v.aid do continue
		delete(c.text); caps_free(c)
		c.text = strings.clone(s.text)
		c.is_caps = v.is_caps; c.dur = v.dur; c.text_size = v.size
		c.text_color = v.color; c.text_font = v.font; c.cap_preset = v.preset
		c.cap_stroke = v.stroke; c.cap_box = v.box; c.cap_box_col = v.box_color; c.cap_upper = v.upper
		for q in s.cues do append(&c.caps, CapCue{q.t0, q.t1, strings.clone(q.text)})
	}
}

// Encerra a sessão de digitação ANTES de assentar/desfazer. Evita um passo por
// caractere e impede que o buffer antigo sobrescreva a restauração no próximo draw.
history_finish_text_edit :: proc() {
	if modal == .Caps do cue_commit_active()
	txt_edit = false
}
