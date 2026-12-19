package main

import "core:os"
import "core:sync"
import "core:thread"

// Um produtor por pipe. O consumidor só vê quadros completos. O slot em
// escrita ainda não conta como pronto, e o de leitura só é liberado após a cópia.
Frame_Ring :: struct {
	reader: ^os.File,
	worker: ^thread.Thread,
	data: []u8,
	size, slots: int,
	mu: sync.Mutex,
	space: sync.Cond,
	head, count: int,
	stop, eof: bool,
	tail_bytes: int,
}

frame_read_full :: proc(r: ^os.File, dst: []u8) -> int {
	total := 0
	for total < len(dst) {
		n, err := os.read(r, dst[total:])
		if n > 0 do total += n
		if n == 0 || err != nil do break
	}
	return total
}

frame_ring_fill :: proc(q: ^Frame_Ring) {
	sync.mutex_lock(&q.mu)
	defer sync.mutex_unlock(&q.mu)
	for {
		for !q.stop && q.count == q.slots do sync.cond_wait(&q.space, &q.mu)
		if q.stop do return
		offset := ((q.head + q.count) % q.slots) * q.size
		sync.mutex_unlock(&q.mu)
		n := frame_read_full(q.reader, q.data[offset:offset+q.size])
		sync.mutex_lock(&q.mu)
		if n != q.size {
			q.tail_bytes = n
			q.eof = true
			return
		}
		q.count += 1
	}
}

// ~11 MiB por fluxo em 720p, até 12 quadros nas resoluções menores.
frame_ring_capacity :: proc(size: int) -> int { return clamp((12 * 1024 * 1024) / size, 4, 12) }

frame_ring_start :: proc(r: ^os.File, size: int) -> ^Frame_Ring {
	q := new(Frame_Ring)
	q.reader = r
	q.size = size
	q.slots = frame_ring_capacity(size)
	q.data = make([]u8, size * q.slots)
	q.worker = thread.create_and_start_with_poly_data(q, frame_ring_fill)
	return q
}

// -1 = ainda preparando. Uma leitura curta só aparece depois de drenar a fila.
frame_ring_take :: proc(q: ^Frame_Ring, dst: []u8) -> int {
	assert(len(dst) == q.size)
	sync.mutex_lock(&q.mu)
	if q.count == 0 {
		n := q.eof ? q.tail_bytes : -1
		sync.mutex_unlock(&q.mu)
		return n
	}
	offset := q.head * q.size
	sync.mutex_unlock(&q.mu)
	copy(dst, q.data[offset:offset+q.size])
	sync.mutex_lock(&q.mu)
	q.head = (q.head + 1) % q.slots
	q.count -= 1
	sync.cond_signal(&q.space)
	sync.mutex_unlock(&q.mu)
	return q.size
}

// O dono encerra o ffmpeg antes do join para desbloquear uma leitura parcial.
frame_ring_close :: proc(slot: ^^Frame_Ring) {
	q := slot^
	if q == nil do return
	sync.mutex_lock(&q.mu)
	q.stop = true
	sync.cond_signal(&q.space)
	sync.mutex_unlock(&q.mu)
	thread.join(q.worker)
	thread.destroy(q.worker)
	delete(q.data)
	free(q)
	slot^ = nil
}
