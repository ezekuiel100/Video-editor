package main

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:thread"
import win "core:sys/windows"

// Value-owned keys travel with the effect through copies, undo and project saves.
motion_put :: proc(e: ^FxSeg, q: MotionKey) {
    if q.t < 0 do return
    i := 0
    for i < e.motion_n && e.motion[i].t < q.t-0.001 do i += 1
    if i < e.motion_n && abs(e.motion[i].t-q.t) < 0.001 { e.motion[i] = q; return }
    if e.motion_n >= MOTION_MAX {
        // Keep manual corrections possible even after filling the automatic track.
        // Replace the nearest interior sample, preserving both endpoints.
        drop := clamp(i, 1, e.motion_n-2)
        if drop > 1 && abs(e.motion[drop-1].t-q.t) < abs(e.motion[drop].t-q.t) do drop -= 1
        for j in drop ..< e.motion_n-1 do e.motion[j] = e.motion[j+1]
        e.motion_n -= 1
        if drop < i do i -= 1
    }
    for j := e.motion_n; j > i; j -= 1 do e.motion[j] = e.motion[j-1]
    e.motion[i] = q; e.motion_n += 1
}

motion_at :: proc(e: FxSeg, time: f32) -> FxSeg {
    r := e
    if e.motion_n == 0 do return r
    t := time-e.start
    q := e.motion[0]
    for i in 1 ..< e.motion_n {
        b := e.motion[i]
        if t < b.t {
            a := clamp((t-q.t)/(b.t-q.t), 0, 1)
            q.x += (b.x-q.x)*a; q.y += (b.y-q.y)*a
            break
        }
        q = b
    }
    r.cx = q.x; r.cy = q.y
    return r
}

// A fixed, normalized appearance anchor prevents frame-to-frame drift. The
// adaptive reference changes only on confident matches; scale search accommodates
// leaning toward/away from the camera without shrinking the user's blur mask.
MOTION_GRID :: 17
MOTION_PIXELS :: MOTION_GRID*MOTION_GRID
MotionTracker :: struct {
    anchor, adaptive: [MOTION_PIXELS]f32,
    x, y, radius, initial_radius: f32,
    misses: int,
}

motion_patch :: proc(im: []u8, w, h: int, x, y, radius: f32, patch: ^[MOTION_PIXELS]f32) -> bool {
    if x-radius < 0 || y-radius < 0 || x+radius >= f32(w) || y+radius >= f32(h) do return false
    sum, sq: f32
    for v in 0 ..< MOTION_GRID do for u in 0 ..< MOTION_GRID {
        xx := int(math.round(x+radius*(2*f32(u)/f32(MOTION_GRID-1)-1)))
        yy := int(math.round(y+radius*(2*f32(v)/f32(MOTION_GRID-1)-1)))
        value := f32(im[clamp(yy,0,h-1)*w+clamp(xx,0,w-1)])
        patch[v*MOTION_GRID+u] = value; sum += value
    }
    mean := sum/f32(MOTION_PIXELS)
    for &v in patch { v -= mean; sq += v*v }
    if sq/f32(MOTION_PIXELS) < 16 do return false
    norm := math.sqrt(sq)
    for &v in patch do v /= norm
    return true
}

motion_tracker_init :: proc(tr: ^MotionTracker, im: []u8, w,h: int, x,y,radius: f32) -> bool {
    tr^ = MotionTracker{x=x,y=y,radius=max(f32(5),radius),initial_radius=max(f32(5),radius)}
    if !motion_patch(im,w,h,x,y,tr.radius,&tr.anchor) do return false
    tr.adaptive = tr.anchor
    return true
}

motion_tracker_step :: proc(tr: ^MotionTracker, im: []u8, w,h: int) -> bool {
    bx,by,br := tr.x,tr.y,tr.radius
    best := f32(-2)
    // Coarse search covers more than twice the old displacement, then refines
    // to single pixels. A short uncertain interval expands reacquisition search.
    for pass in 0 ..< 4 {
        if pass==2 && best>=0.55 && tr.misses==0 do continue
        range_ := pass==0 ? 8 : (pass==1 ? (tr.misses>0 ? 48 : 28) : (pass==2 ? 64 : 5))
        step := (pass==1 || pass==2) ? 4 : 1
        center_x,center_y,center_r := tr.x,tr.y,tr.radius
        if pass==3 { center_x=bx; center_y=by; center_r=br }
        if pass==2 do center_r=tr.initial_radius
        scale_steps := pass==0 ? 0 : (pass==2 ? 2 : 1)
        for si in -scale_steps ..= scale_steps {
            scale := 1+f32(si)*(pass==1 ? f32(0.1) : (pass==2 ? f32(0.2) : f32(0.03)))
            rr := clamp(center_r*scale,tr.initial_radius*0.5,tr.initial_radius*1.6)
            for dy := -range_; dy <= range_; dy += step do for dx := -range_; dx <= range_; dx += step {
                xx,yy := center_x+f32(dx),center_y+f32(dy)
                patch: [MOTION_PIXELS]f32
                if !motion_patch(im,w,h,xx,yy,rr,&patch) do continue
                score: f32
                for v,i in patch do score += v*(tr.anchor[i]*0.8+tr.adaptive[i]*0.2)
                score -= ((xx-tr.x)*(xx-tr.x)+(yy-tr.y)*(yy-tr.y))*0.00001
                if score>best { best=score; bx=xx; by=yy; br=rr }
            }
        }
    }
    if best < 0.5 { tr.misses += 1; return false }
    tr.x=bx; tr.y=by; tr.radius=br; tr.misses=0
    if best>0.65 {
        patch: [MOTION_PIXELS]f32
        if motion_patch(im,w,h,bx,by,br,&patch) {
            norm: f32
            for &v,i in tr.adaptive { v=v*0.9+patch[i]*0.1; norm+=v*v }
            norm=math.sqrt(norm)
            if norm>0 do for &v in tr.adaptive do v/=norm
        }
    }
    return true
}

// Pairwise entry point retained for the small translation/loss regression tests.
motion_match :: proc(prev,next: []u8,w,h,x,y,radius: int) -> (nx,ny: int,ok: bool) {
    tr: MotionTracker
    if !motion_tracker_init(&tr,prev,w,h,f32(x),f32(y),f32(radius)) do return x,y,false
    ok=motion_tracker_step(&tr,next,w,h)
    return int(math.round(tr.x)),int(math.round(tr.y)),ok
}

motion_thr: ^thread.Thread
motion_done, motion_stop: bool
motion_job: win.HANDLE
motion_path: string
motion_original, motion_result: FxSeg
motion_segment: Seg
motion_idx, motion_si, motion_w, motion_h: int
motion_begin, motion_duration, motion_source, motion_speed: f32
motion_progress: i32
motion_lost: bool
motion_frames: int

motion_cancel :: proc() {
    if motion_thr == nil do return
    intrinsics.atomic_store(&motion_stop, true)
    if motion_job != nil do TerminateJobObject(motion_job, 1)
}

motion_start :: proc(target: int = -1, x: f32 = 0, y: f32 = 0) {
    if motion_thr != nil do return
    e: FxSeg
    if target >= 0 {
        if !motion_object_ok(target) do return
        obj := segs[target]
        e = FxSeg{start=obj.start,dur=obj.dur,track=obj.track,cx=x,cy=y,radius=0.10}
    } else {
        if fx_sel < 0 || fx_sel >= nfx do return
        e = fxsegs[fx_sel]
    }
    if track_locked[e.track] { set_toast("Trilha bloqueada"); return }
    t := st.playhead
    if t < e.start || t >= e.start+e.dur { set_toast("Posicione o cursor dentro do efeito"); return }
    si := -1
    for i in 0 ..< nsegs {
        s := segs[i]
        if target >= 0 && s.track >= e.track do continue
        if !seg_ready(i) || s.aonly || is_audio_track(s.track) || track_hidden[s.track] || s.track > e.track do continue
        if t < s.start || t >= s.start+s.dur do continue
        if si < 0 || s.track >= segs[si].track do si = i
    }
    if si < 0 { set_toast("Nenhum video sob a regiao"); return }
    s := segs[si]; c := seg_src(si)
    if c.is_img || c.is_text || c.is_caps || c.is_audio { set_toast("Selecione uma regiao sobre um video"); return }
    if seg_cropped(si) || s.zoom_anim || s.rot != 0 || s.px != 0 || s.py != 0 || (s.scale != 0 && s.scale != 1) || s.bulge != 0 || s.motion_n > 0 {
        set_toast("Rastreamento: use video sem transformacao ou recorte"); return
    }
    motion_target = target
    if target >= 0 do motion_object_original = segs[target]
    motion_original = e; motion_result = e; motion_segment = s
    motion_idx = fx_sel; motion_si = si
    motion_begin = t
    motion_duration = min(e.start+e.dur-t, s.start+s.dur-t)
    // Do not cross another edit on this track.
    for i in 0 ..< nsegs {
        q := segs[i]
        if q.track >= s.track && q.track <= e.track && q.start > t && !q.aonly && !track_hidden[q.track] do motion_duration = min(motion_duration, q.start-t)
    }
    if motion_duration < 0.1 { set_toast("Trecho curto demais para rastrear"); return }
    motion_speed = seg_speed(si)
    motion_source = s.in_off+(t-s.start)*motion_speed
    motion_w = 320; motion_h = clamp(int(320/proj_ar), 32, 640)
    motion_path = strings.clone(c.path)
    motion_done = false; motion_stop = false; motion_lost = false; motion_progress = 0; motion_frames = 0
    motion_job = make_kill_job()
    st.playing = false
    motion_thr = thread.create_and_start(motion_worker)
    set_toast("Rastreando ate o fim do trecho. Cancelar descarta o resultado.")
}

motion_worker :: proc() {
    defer intrinsics.atomic_store(&motion_done, true)
    context.allocator = context.temp_allocator
    defer free_all(context.temp_allocator)
    if intrinsics.atomic_load(&motion_stop) do return
    vf := fmt.tprintf("setpts=(PTS-STARTPTS)/%.6f,fps=15,scale=%d:%d:force_original_aspect_ratio=decrease,pad=%d:%d:(ow-iw)/2:(oh-ih)/2,format=gray", motion_speed, motion_w, motion_h, motion_w, motion_h)
    args := []string{"ffmpeg", "-v", "error", "-ss", fmt.tprintf("%.6f", motion_source), "-i", motion_path, "-an", "-vf", vf, "-t", fmt.tprintf("%.6f", motion_duration), "-f", "rawvideo", "-pix_fmt", "gray", "pipe:1"}
    p, pipe, _, err := spawn(args, stdout=true)
    if err != nil do return
    defer { _, _ = os.process_wait(p) }
    defer os.close(pipe)
    if motion_job != nil do AssignProcessToJobObject(motion_job, win.HANDLE(p.handle))
    if g_job != nil do AssignProcessToJobObject(g_job, win.HANDLE(p.handle))
    defer win.TerminateProcess(win.HANDLE(p.handle), 0)
    if intrinsics.atomic_load(&motion_stop) do return
    next := make([]u8, motion_w*motion_h)
    e := motion_at(motion_original, motion_begin)
    x,y := (e.cx+0.5)*f32(motion_w),(e.cy+0.5)*f32(motion_h)
    r := max(f32(0.08),e.radius)*f32(motion_h)*0.85
    // Retain the prefix on a retry. Analyze every frame at 15 Hz, but distribute
    // stored keys across the whole interval instead of stopping at 30 seconds.
    motion_result.motion_n = 0
    for q in motion_original.motion[:motion_original.motion_n] do if q.t < motion_begin-e.start do motion_put(&motion_result,q)
    available := MOTION_MAX-motion_result.motion_n
    if available<2 { motion_lost=true; return }
    interval := max(f32(1.0/15),motion_duration/f32(available-1))
    next_key := f32(0)
    tracker: MotionTracker
    last: MotionKey
    expected := int(math.ceil(motion_duration*15))
    for frame in 0 ..< expected {
        if intrinsics.atomic_load(&motion_stop) do return
        n := 0
        for n<len(next) {
            got,er := os.read(pipe,next[n:]); n+=got
            if got==0 || er!=nil do break
        }
        if n!=len(next) {
            if frame<expected-1 do motion_lost=true
            break
        }
        intrinsics.atomic_store(&motion_progress,i32(f32(frame)/15/motion_duration*100))
        if frame==0 {
            if !motion_tracker_init(&tracker,next,motion_w,motion_h,x,y,r) { motion_lost=true; break }
        } else if !motion_tracker_step(&tracker,next,motion_w,motion_h) {
            // Keep the last reliable appearance during brief occlusions. Accepted
            // keys bridge the gap; uncertain frames never retrain the tracker.
            if tracker.misses>=30 { motion_lost=true; break }
            continue
        }
        last={motion_begin-e.start+f32(frame)/15,tracker.x/f32(motion_w)-0.5,tracker.y/f32(motion_h)-0.5}
        if f32(frame)/15+0.0001>=next_key && motion_result.motion_n<MOTION_MAX-1 {
            motion_put(&motion_result,last)
            next_key+=interval
        }
        motion_frames+=1
    }
    if motion_frames>0 do motion_put(&motion_result,last)
    if tracker.misses>0 do motion_lost=true

}

motion_poll :: proc() {
    if motion_thr == nil || !intrinsics.atomic_load(&motion_done) do return
    thread.join(motion_thr); thread.destroy(motion_thr); motion_thr = nil
    if motion_job != nil { win.CloseHandle(motion_job); motion_job = nil }
    delete(motion_path); motion_path = ""
    if intrinsics.atomic_load(&motion_stop) { set_toast("Rastreamento cancelado"); return }
    if motion_si >= nsegs || segs[motion_si] != motion_segment ||
       (motion_target < 0 && (motion_idx >= nfx || fxsegs[motion_idx] != motion_original)) ||
       (motion_target >= 0 && (motion_target >= nsegs || segs[motion_target] != motion_object_original)) {
        set_toast("Projeto alterado; rastreamento descartado"); return
    }
    if motion_frames < 2 { set_toast("Nao foi possivel rastrear. Escolha uma regiao com detalhes."); return }
    if motion_target >= 0 {
        obj := &segs[motion_target]
        first := motion_result.motion[0]
        obj.px = first.x; obj.py = first.y; obj.motion_offset = 0
        obj.motion_n = min(SEG_MOTION_MAX,motion_result.motion_n)
        for i in 0 ..< obj.motion_n {
            q := motion_result.motion[i*(motion_result.motion_n-1)/(obj.motion_n-1)]
            obj.motion[i] = {q.t,q.x-first.x,q.y-first.y}
        }
    } else { fxsegs[motion_idx] = motion_result }
    dirty = true
    st.playing = false
    st.playhead = motion_result.start + motion_result.motion[motion_result.motion_n-1].t
    if motion_lost {
        set_toast(cs(fmt.tprintf("Rastreamento parcial ate %.2fs: referencia perdida. Corrija o alvo e retome.",st.playhead)))
    } else {
        set_toast(cs(fmt.tprintf("Trecho rastreado ate %.2fs. Revise no preview.",st.playhead)))
    }
}

// Balanced piecewise expression avoids FFmpeg's recursion limit on long tracks.
motion_expr :: proc(e: ^FxSeg, axis: int, lo, hi: int) -> string {
    a := e.motion[lo]; av := axis == 0 ? a.x : a.y
    if hi <= lo do return fmt.tprintf("%.6f", av+0.5)
    if hi == lo+1 {
        b := e.motion[hi]; bv := axis == 0 ? b.x : b.y
        return fmt.tprintf("(%.6f+(%.6f)*clip((T-%.6f)/%.6f\\,0\\,1))", av+0.5, bv-av, e.start+a.t, max(f32(0.0001), b.t-a.t))
    }
    m := (lo+hi)/2
    return fmt.tprintf("if(lt(T\\,%.6f)\\,%s\\,%s)", e.start+e.motion[m].t, motion_expr(e,axis,lo,m), motion_expr(e,axis,m,hi))
}

motion_export :: proc(fb: ^strings.Builder, e: FxSeg, k, w, h: int, gate := "enable=1") {
    ee := e
    x := motion_expr(&ee, 0, 0, e.motion_n-1); y := motion_expr(&ee, 1, 0, e.motion_n-1)
    rad := e.radius <= 0 ? f32(0.22) : e.radius
    dist := e.angle < 0.5 ? fmt.tprintf("max(abs((X/W-(%s))*%.6f)\\,abs(Y/H-(%s)))",x,f32(w)/f32(h),y) : fmt.tprintf("hypot((X/W-(%s))*%.6f\\,Y/H-(%s))",x,f32(w)/f32(h),y)
    mask := e.angle < 0.5 ? fmt.tprintf("lte(%s\\,%.6f)",dist,rad) : fmt.tprintf("clip((%.6f-%s)/0.03\\,0\\,1)",rad,dist)
    r := clamp(e.amount,0,1)*0.10*f32(min(w,h))
    mw := min(w,320); mh := max(2,int(f32(mw)*f32(h)/f32(w)))
    fmt.sbprintf(fb,"split[mtA%d][mtB%d];[mtB%d]boxblur=lr=%.1f:lp=3:cr=%.1f:cp=3:%s,format=rgba,split[mtR%d][mtW%d];[mtW%d]scale=%d:%d,format=gray,geq=lum='255*(%s)':%s,scale=%d:%d,format=gray[mtM%d];[mtR%d][mtM%d]alphamerge[mtC%d];[mtA%d][mtC%d]overlay=0:0", k,k,k,r,r/2,gate,k,k,k,mw,mh,mask,gate,w,h,k,k,k,k,k,k)
}


motion_target: int = -1
motion_object_original: Seg
motion_pick: int = -1
motion_pick_consumed: bool

motion_object_ok :: proc(i: int) -> bool {
    if i < 0 || i >= nsegs || !seg_ready(i) || seg_audio_like(i) do return false
    return !track_locked[segs[i].track] && (seg_src(i).is_img || seg_src(i).is_text)
}

motion_arm :: proc() {
    if motion_thr != nil { motion_cancel(); return }
    if motion_pick >= 0 { motion_pick = -1; return }
    if !motion_object_ok(selected) { set_toast("Selecione uma imagem ou texto sobre o video"); return }
    if st.playhead < segs[selected].start || st.playhead >= segs[selected].start+segs[selected].dur {
        set_toast("Posicione o cursor dentro da imagem ou texto"); return
    }
    motion_pick = selected; st.playing = false; src_preview = -1; crop_mode = false
    set_toast("Clique no ponto do video a acompanhar. Esc cancela.")
}

motion_seg_at :: proc(s: Seg, time: f32) -> Seg {
    r := s
    key_apply(&r,time)
    if s.motion_n == 0 do return r
    e := FxSeg{start=s.start-s.motion_offset,motion_n=s.motion_n}
    e.motion=s.motion
    pos := motion_at(e,time)
    r.px += pos.cx; r.py += pos.cy
    return r
}

motion_seg_remove :: proc(i: int) {
    if !motion_object_ok(i) do return
    pos := motion_seg_at(segs[i],st.playhead)
    segs[i].px=pos.px; segs[i].py=pos.py; segs[i].motion_n=0; segs[i].motion_offset=0
    dirty=true
}

motion_seg_export :: proc(s: Seg, ox,oy: string) -> (string,string) {
    if s.motion_n == 0 do return ox,oy
    e := FxSeg{start=s.start-s.motion_offset,motion_n=s.motion_n}
    e.motion=s.motion
    x,_ := strings.replace_all(motion_expr(&e,0,0,e.motion_n-1),"T","t",context.temp_allocator)
    y,_ := strings.replace_all(motion_expr(&e,1,0,e.motion_n-1),"T","t",context.temp_allocator)
    return fmt.tprintf("%s+((%s)-0.5)*main_w",ox,x),fmt.tprintf("%s+((%s)-0.5)*main_h",oy,y)
}
