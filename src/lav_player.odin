package main

import "core:sync"
import "core:thread"
import "core:time"

// Anel indexado pelo tempo da fonte. Conserva dois quadros anteriores e
// preenche o restante à frente. Só o produtor toca no decoder e no scratch.
LavPlayer :: struct {
	clip: ^Clip,
	hw: string,
	worker: ^thread.Thread,
	mu: sync.Mutex,
	wake: sync.Cond,
	stop, failed: bool,
	version, wanted, next, late: int,
	fps: f32,
	size, slots: int,
	data: []u8,
	labels: [12]int,
	preview: []u8,
	preview_t: f32,
	preview_ready: bool,
	used: time.Tick,
	presented: bool, // textura atual foi publicada por este player (main)
}

lav_player_start :: proc(c: ^Clip, l, fps: f32) -> ^LavPlayer {
	p := new(LavPlayer)
	p.clip = c
	if c.preview_path == "" && (c.vw >= 2560 || c.vcodec == "av1") do p.hw = use_cuvid(c)
	p.size = cframe(c)
	p.slots = frame_ring_capacity(p.size)
	p.data = make([]u8, p.size * p.slots)
	p.preview = make([]u8, p.size)
	lav_player_reset(p, int(l*fps + 0.0001), fps)
	p.worker = thread.create_and_start_with_poly_data(p, lav_player_worker)
	if p.worker == nil do p.failed = true
	return p
}

lav_player_reset :: proc(p: ^LavPlayer, idx: int, fps: f32) {
	p.version += 1
	p.late = 0
	p.fps = fps
	p.next = idx
	p.wanted = idx
	p.preview_ready = false
	p.presented = false
	for &label in p.labels do label = -1
}

lav_player_close :: proc(c: ^Clip) {
	p := c.player
	if p == nil do return
	if p.worker != nil {
		sync.mutex_lock(&p.mu)
		p.stop = true
		sync.cond_signal(&p.wake)
		sync.mutex_unlock(&p.mu)
		thread.join(p.worker)
		thread.destroy(p.worker)
	}
	delete(p.data)
	delete(p.preview)
	free(p)
	c.player = nil
}

lav_player_worker :: proc(p: ^LavPlayer) {
	c := p.clip
	dec: LavDec
	defer lav_close(&dec)
	scratch := make([]u8, p.size)
	defer delete(scratch)
	opened := lav_open_into(c, -1, &dec, p.hw) != nil
	if !opened && p.hw != "" do opened = lav_open_into(c, -1, &dec) != nil
	last_version := -1
	sync.mutex_lock(&p.mu)
	defer sync.mutex_unlock(&p.mu)
	if !opened { p.failed = true; return }
	for {
		for !p.stop && p.next >= p.wanted + p.slots - 2 do sync.cond_wait(&p.wake, &p.mu)
		if p.stop do return
		// Se o relógio avançou durante o seek, não converte quadros vencidos.
		version, idx := p.version, max(p.next, p.wanted)
		target := f64(idx) / f64(p.fps)
		sync.mutex_unlock(&p.mu)

		// Em saltos, mostra o primeiro quadro do GOP enquanto refina o alvo.
		// Marca o seek como pendente para continuar sem voltar ao mesmo keyframe.
		ok := true
		if version == last_version && target >= dec.request_t {
			// Após um salto demorado o relógio já avançou. Continue a partir
			// do decoder quente em vez de repetir o seek ao mesmo keyframe.
			dec.pending = true
			dec.request_t = target
		} else if lav_needs_seek(&dec, target) {
			ok = lav_seek_first(c, &dec, target)
			if ok && c.preview_path == "" && target - dec.frame_t > 0.10 && lav_convert(c, &dec, scratch) {
				sync.mutex_lock(&p.mu)
				if p.stop || p.version != version do continue
				copy(p.preview, scratch)
				p.preview_t = f32(dec.frame_t)
				p.preview_ready = true
				sync.mutex_unlock(&p.mu)
			}
			dec.pending = true
			dec.request_t = target
		}
		last_version = version
		began := time.tick_now()
		for ok {
			retry := false
			ok = lav_decode_into(c, &dec, target, scratch, &retry, budget_ms = 12)
			if !retry || time.tick_since(began) > 2*time.Second do break
			sync.mutex_lock(&p.mu)
			stale := p.stop || version != p.version
			sync.mutex_unlock(&p.mu)
			if stale do break
			ok = true
		}

		sync.mutex_lock(&p.mu)
		if p.stop || version != p.version do continue
		if !ok { p.failed = true; return }
		// Conteúdo pesado demais para a CPU: devolve o clipe ao caminho
		// com NVDEC se o atraso persistir mesmo pulando quadros vencidos.
		if f32(p.wanted-idx) > 0.25*p.fps {
			p.late += 1
			if p.late >= 3 { p.failed = true; return }
		} else {
			p.late = 0
		}
		slot := idx % p.slots
		copy(p.data[slot*p.size:][:p.size], scratch)
		p.labels[slot] = idx
		p.preview_ready = false
		p.next = idx + 1
	}
}

// Retorna o quadro mais recente que não ultrapassa o alvo. O renderizador
// nunca espera o seek terminar e um pedido novo invalida o trabalho em voo.
lav_player_take :: proc(p: ^LavPlayer, l, fps, shown: f32, dst: []u8) -> (stamp: f32, ready, failed: bool) {
	sync.mutex_lock(&p.mu)
	defer sync.mutex_unlock(&p.mu)
	p.used = time.tick_now()
	if p.failed do return 0, false, true
	idx := int(l*fps + 0.0001)
	cached := p.labels[idx % p.slots] == idx
	if fps != p.fps || (!cached && (idx < p.wanted || idx - p.wanted > max(2, int(fps*0.15)))) {
		lav_player_reset(p, idx, fps)
	}
	p.wanted = idx
	sync.cond_signal(&p.wake)
	best := min(idx, p.next-1)
	if best >= 0 && p.labels[best % p.slots] == best {
		t := f32(best)/fps
		if p.presented && shown == t do return 0, false, false
		offset := best % p.slots * p.size
		copy(dst, p.data[offset:offset+p.size])
		p.presented = true
		return t, true, false
	}
	if p.preview_ready && (shown < 0 || abs(shown-l) > abs(p.preview_t-l)) {
		p.preview_ready = false
		p.presented = false
		copy(dst, p.preview)
		return p.preview_t, true, false
	}
	return 0, false, false
}
