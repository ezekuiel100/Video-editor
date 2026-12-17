package main

import "core:fmt"
import "core:strings"
import rl "vendor:raylib"

KeyPoint :: struct { t, v: f32 }
Curve :: struct {
    points: [32]KeyPoint,
    n, mode: int,
    handles: [2]f32,
}
Animation :: struct {
    offset: f32,
    curves: [8]Curve,
}
KEY_EPS :: 0.004

key_field :: proc(s: ^Seg, p: int) -> ^f32 {
    fields := [8]^f32{&s.scale,&s.px,&s.py,&s.rot,&s.opacity,&s.fx_bright,&s.fx_contrast,&s.fx_satur}
    return fields[p]
}

key_time :: proc(s: ^Seg, t: f32) -> f32 {
    return s.anim.offset + clamp(t-s.start,0,s.dur)
}

key_index :: proc(c: ^Curve, t: f32) -> int {
    for q,i in c.points[:c.n] do if abs(q.t-t) <= KEY_EPS do return i
    return -1
}

key_put :: proc(c: ^Curve, t,v: f32) -> bool {
    if i := key_index(c,t); i >= 0 {
        c.points[i].v = v
        return true
    }
    if c.n == len(c.points) do return false
    i := c.n
    for i > 0 && c.points[i-1].t > t {
        c.points[i] = c.points[i-1]
        i -= 1
    }
    c.points[i] = {t,v}
    c.n += 1
    return true
}

key_eval :: proc(c: ^Curve, t, base: f32) -> f32 {
    if c.n == 0 do return base
    if t <= c.points[0].t do return c.points[0].v
    for i in 1..<c.n {
        a,b := c.points[i-1],c.points[i]
        if t >= b.t do continue
        u := (t-a.t)/(b.t-a.t)
        u = key_progress(c,u)
        return a.v+(b.v-a.v)*u
    }
    return c.points[c.n-1].v
}

key_apply :: proc(s: ^Seg, t: f32) {
    local := key_time(s,t)
    for &c,p in s.anim.curves {
        if c.n > 0 do key_field(s,p)^ = key_eval(&c,local,0)
    }
}

key_write :: proc(s: ^Seg, p: int, v: f32) {
    c := &s.anim.curves[p]
    if c.n == 0 {
        key_field(s,p)^ = v
    } else if !key_put(c,key_time(s,st.playhead),v) {
        set_toast("Limite de 32 keyframes por propriedade")
    }
}

key_any :: proc(a: Animation) -> bool {
    for c in a.curves do if c.n > 0 do return true
    return false
}

key_diamond :: proc(x,y: f32, color: rl.Color) {
    rl.DrawRectanglePro({x,y,8,8},{4,4},45,color)
}

key_selected: int
key_button :: proc(s: ^Seg, p: int, x,y: f32) {
    c := &s.anim.curves[p]
    t := key_time(s,st.playhead)
    i := key_index(c,t)
    r := rl.Rectangle{x,y,22,INSP_ROW_H}
    hot := hovered(r)
    if hot || key_selected == p && c.n > 0 do rl.DrawRectangleRounded(r,0.4,4,ACCENT_BG)
    key_diamond(x+11,y+INSP_ROW_H/2,c.n > 0 ? ACCENT : MUTED)
    if i < 0 do key_diamond_inner(x+11,y+INSP_ROW_H/2)
    if hot && rl.IsMouseButtonPressed(.RIGHT) && c.n > 0 {
        key_field(s,p)^ = key_eval(c,t,0)
        c^ = {}
        set_toast("Animação removida desta propriedade")
        return
    }
    if clicked(r) {
        key_selected = p
        if i >= 0 {
            key_field(s,p)^ = c.points[i].v
            for j in i..<c.n-1 do c.points[j] = c.points[j+1]
            c.n -= 1
            c.points[c.n] = {}
        } else {
            v := key_eval(c,t,key_field(s,p)^)
            if !key_put(c,t,v) do set_toast("Limite de 32 keyframes por propriedade")
        }
    }
}

key_diamond_inner :: proc(x,y:f32) {
    rl.DrawRectanglePro({x,y,5,5},{2.5,2.5},45,SUNK)
}

key_bar :: proc(s: ^Seg, x,y,w:f32, first,last:int) {
    names := [8]cstring{"Escala","X","Y","Rotação","Opacidade","Brilho","Contraste","Saturação"}
    modes := [4]cstring{"Linear","Suave","Manter","Bézier"}
    p := key_selected
    if p < first || p >= last || s.anim.curves[p].n == 0 {
        p = first
        for k in first..<last do if s.anim.curves[k].n > 0 { p=k; break }
    }
    c := &s.anim.curves[p]
    if c.n == 0 {
        txt("Keyframes  ·  clique no losango",x,y+5,FS_SM,MUTED)
        return
    }
    if ui_btn({x,y,w-148,24},fmt.ctprintf("%s (%d)",names[p],c.n),false) {
        for k in 1..=last-first {
            j := first+(p-first+k)%(last-first)
            if s.anim.curves[j].n > 0 { key_selected=j; break }
        }
    }
    if ui_btn({x+w-144,y,82,24},modes[c.mode],true) {
        graph = {si=selected, property=p, name=names[p], draft=c^, drag=-1}
        modal = .Graph
        return
    }
    for d in 0..<2 {
        if ui_btn({x+w-58+30*f32(d),y,28,24},d==0 ? "<" : ">",false) {
            for k in 0..<c.n {
                q := c.points[d==0 ? c.n-1-k : k]
                t := s.start+(q.t-s.anim.offset)
                if t < s.start || t > s.start+s.dur do continue
                if (d==0 && t < st.playhead-KEY_EPS) || (d==1 && t > st.playhead+KEY_EPS) {
                    seek_global(t)
                    break
                }
            }
        }
    }
}

// Sum bounded ramps so the filter depth stays small even on long curves.
key_expr :: proc(s: Seg, p:int, clock:string="t") -> string {
    a := s
    c := a.anim.curves[p]
    if c.n == 0 do return fmt.tprintf("%.7f",key_field(&a,p)^)
    b := strings.builder_make(context.temp_allocator)
    fmt.sbprintf(&b,"(%.7f",c.points[0].v)
    t := fmt.tprintf("clip(%s-(%.6f),0,%.6f)",clock,s.start,s.dur)
    for i in 1..<c.n {
        l,r := c.points[i-1],c.points[i]
        u := fmt.tprintf("clip((%s-(%.6f))/%.7f,0,1)",t,l.t-a.anim.offset,r.t-l.t)
        if c.mode == 1 || c.mode == 3 {
            a1,a2,a3 := key_coefficients(&c)
            u=fmt.tprintf("(%s*(%.9f+%s*(%.9f+%s*(%.9f))))",u,a1,u,a2,u,a3)
        }
        if c.mode == 2 do u=fmt.tprintf("gte(%s,%.6f)",t,r.t-a.anim.offset)
        fmt.sbprintf(&b,"+(%.7f)*%s",r.v-l.v,u)
    }
    strings.write_string(&b,")")
    return strings.to_string(b)
}

key_xy :: proc(s:Seg, x,y:string) -> (string,string) {
    ox,oy := x,y
    if s.anim.curves[1].n > 0 do ox=fmt.tprintf("%s+(%s-(%.4f))*main_w",x,key_expr(s,1),s.px)
    if s.anim.curves[2].n > 0 do oy=fmt.tprintf("%s+(%s-(%.4f))*main_h",y,key_expr(s,2),s.py)
    return ox,oy
}

key_filters :: proc(b:^strings.Builder,s:Seg) {
    if s.anim.curves[4].n>0 {
        fmt.sbprintf(b,",format=gbrap,geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)':a='alpha(X,Y)*%s':interpolation=nearest,format=rgba",key_expr(s,4,"T"))
    }
    if s.anim.curves[3].n>0 {
        fmt.sbprintf(b,",rotate='%s*PI/180':c=none:ow='ceil(hypot(iw,ih)/2)*2':oh=ow",key_expr(s,3))
    }
    if s.anim.curves[0].n>0 {
        sc := key_expr(s,0)
        fmt.sbprintf(b,",scale=w='max(2,round(iw*%s/2)*2)':h='max(2,round(ih*%s/2)*2)':eval=frame,setsar=1",sc,sc)
    }
}

// Only remove the transforms that will be reapplied by FFmpeg.
key_text_base :: proc(s:Seg) -> Seg {
    r := s
    if s.anim.curves[0].n>0 do r.scale=1
    if key_any(s.anim) { r.px=0; r.py=0 }
    if s.anim.curves[3].n>0 do r.rot=0
    if s.anim.curves[4].n>0 do r.opacity=1
    return r
}

key_text_xy :: proc(s:Seg,x,y:string) -> (string,string) {
    if !key_any(s.anim) do return x,y
    return fmt.tprintf("%s+(%s)*main_w",x,key_expr(s,1)),fmt.tprintf("%s+(%s)*main_h",y,key_expr(s,2))
}
