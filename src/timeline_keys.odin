package main

import rl "vendor:raylib"
import "core:fmt"

Timeline_Key :: struct { si, p, k: int }
key_drag: Timeline_Key
key_drag_x, key_drag_t: f32

timeline_key_hit :: proc(m: rl.Vector2) -> Timeline_Key {
    best := Timeline_Key{si=-1}
    if src_preview>=0 || fullscreen_preview || !hovered(g_vlane) || fx_bar_at(m)>=0 do return best
    tr := track_at_y(m.y)
    if track_locked[tr] || abs(m.y-(track_y(tr)+th(tr)-13))>7 do return best
    distance := f32(8)
    for i in 0..<nsegs {
        s := &segs[i]
        if s.track!=tr || !seg_ready(i) || seg_audio_like(i) do continue
        if m.x<tl_x(s.start)-8 || m.x>tl_x(s.start+s.dur)+8 do continue
        for &c,p in s.anim.curves {
            for q,k in c.points[:c.n] {
                local := q.t-s.anim.offset
                if local<0 || local>s.dur do continue
                d := abs(m.x-tl_x(s.start+local))
                if d>distance do continue
                if d==distance && best.si>=0 {
                    if best.si!=i && i!=selected do continue
                    if best.si==i && p!=key_selected do continue
                }
                best={i,p,k}
                distance=d
            }
        }
    }
    return best
}

key_remove :: proc(s:^Seg, p,k:int) {
    c := &s.anim.curves[p]
    if k<0 || k>=c.n do return
    if c.n==1 do key_field(s,p)^=c.points[k].v
    for j in k..<c.n-1 do c.points[j]=c.points[j+1]
    c.n-=1
    c.points[c.n]={}
}

// Reorder on crossing, but never overwrite a neighbouring key.
key_retime :: proc(s:^Seg, p,k:int, t:f32) -> int {
    c := &s.anim.curves[p]
    if k<0 || k>=c.n do return -1
    dest := clamp(t,s.anim.offset,s.anim.offset+s.dur)
    for q,j in c.points[:c.n] {
        if j!=k && abs(q.t-dest)<=KEY_EPS do return k
    }
    i := k
    v := c.points[k].v
    for i>0 && c.points[i-1].t>dest {
        c.points[i]=c.points[i-1]
        i-=1
    }
    for i+1<c.n && c.points[i+1].t<dest {
        c.points[i]=c.points[i+1]
        i+=1
    }
    c.points[i]={dest,v}
    return i
}

timeline_key_select :: proc(hit:Timeline_Key) {
    selected=hit.si
    key_selected=hit.p
    bin_sel=-1
    sel_trans=-1
    fx_sel=-1
    clear_sel_gap()
    bin_clear_marks()
    fx_clear_marks()
    seg_clear_marks()
    seg_marked[selected]=true
}

timeline_key_update :: proc(mx:f32) {
    h := &key_drag
    if h.si<0 || h.si>=nsegs || selected!=h.si || track_locked[segs[h.si].track] {
        st.drag=.None
        return
    }
    s := &segs[h.si]
    h.k=key_retime(s,h.p,h.k,key_drag_t+(mx-key_drag_x)/pps())
    if h.k<0 { st.drag=.None; return }
    st.playhead=s.start+(s.anim.curves[h.p].points[h.k].t-s.anim.offset)
    scrub_at_playhead()
}

timeline_key_hint :: proc(hit:Timeline_Key) {
    s := &segs[hit.si]
    t := s.anim.curves[hit.p].points[hit.k].t-s.anim.offset
    x,y := tl_x(s.start+t),track_y(s.track)+th(s.track)-13
    key_diamond(x,y,ACCENT)
    label := fmt.ctprintf("%s  %.3fs  |  Arraste ou remova com botão direito",key_names[hit.p],t)
    w := min(f32(370),g_vlane.width)
    lx := clamp(x-w/2,g_vlane.x,g_vlane.x+g_vlane.width-w)
    rl.DrawRectangleRounded({lx,y-36,w,24},0.25,4,SUNK)
    txt(label,lx+8,y-32,FS_SM,TEXT)
}
