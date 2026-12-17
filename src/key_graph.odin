package main

import "core:fmt"
import rl "vendor:raylib"

// With control times 1/3 and 2/3, x(u) = u. The preview and FFmpeg
// can evaluate the same polynomial without solving an inverse cubic.
key_coefficients :: proc(c: ^Curve) -> (f32,f32,f32) {
    h := c.mode == 1 ? [2]f32{0,1} : c.handles
    return 3*h[0], 3*(h[1]-2*h[0]), 1+3*(h[0]-h[1])
}

key_progress :: proc(c: ^Curve, u:f32) -> f32 {
    if u <= 0 do return 0
    if u >= 1 do return 1
    if c.mode == 2 do return 0
    if c.mode == 0 do return u
    a,b,d := key_coefficients(c)
    return clamp(u*(a+u*(b+u*d)),0,1)
}

graph: struct {
    si, property, drag: int,
    name: cstring,
    draft: Curve,
    ready: bool,
    grab: f32,
}

draw_key_graph :: proc(sw,sh:f32) {
    if graph.si<0 || graph.si>=nsegs || selected!=graph.si {
        modal=.None
        return
    }
    // Ignore the press that opened the dialog in this draw pass.
    if !graph.ready {
        graph.ready=true
        return
    }
    c := &graph.draft
    w,h := min(sw-32, f32(660)), min(sh-32, f32(470))
    x,y := (sw-w)/2,(sh-h)/2
    rl.DrawRectangleRec({0,0,sw,sh},SCRIM)
    rl.DrawRectangleRounded({x,y,w,h},0.04,8,SURFACE)
    txt(fmt.ctprintf("Curvas  /  %s",graph.name),x+22,y+16,FS_XL,TEXT)
    txt("A curva vale para todos os intervalos desta propriedade.",x+22,y+47,FS_SM,MUTED)
    labels := [5]cstring{"Linear","Acelerar","Desacelerar","Suave","Manter"}
    modes := [5]int{0,3,3,1,2}
    presets := [5][2]f32{{1.0/3,2.0/3},{0,1.0/3},{2.0/3,1},{0,1},{0,0}}
    bw := (w-40)/5
    for label,i in labels {
        active := c.mode==modes[i] && (c.mode!=3 || c.handles==presets[i])
        if ui_btn({x+20+bw*f32(i),y+72,bw-4,28},label,active) {
            c.mode=modes[i]
            c.handles=c.mode==3 ? presets[i] : [2]f32{}
        }
    }
    left,bottom := x+68,y+h-96
    gw,gh := w-104,h-222
    rl.DrawRectangleRec({left,bottom-gh,gw,gh},SUNK)
    for i in 0..=4 {
        f := f32(i)/4
        xx,yy := left+gw*f,bottom-gh*f
        rl.DrawLineEx({xx,bottom},{xx,bottom-gh},1,LINE)
        rl.DrawLineEx({left,yy},{left+gw,yy},1,LINE)
        txt(fmt.ctprintf("%d%%",i*25),left-44,yy-7,FS_SM,MUTED)
        txt(fmt.ctprintf("%d%%",i*25),xx-12,bottom+10,FS_SM,MUTED)
    }
    start,end := rl.Vector2{left,bottom},rl.Vector2{left+gw,bottom-gh}
    rl.DrawLineEx(start,end,1,MUTED)
    if !rl.IsMouseButtonDown(.LEFT) do graph.drag=-1
    if c.mode!=2 {
        handles := c.mode==0 ? presets[0] : (c.mode==1 ? presets[3] : c.handles)
        for v,i in handles {
            xx := left+gw*f32(i+1)/3
            yy := bottom-gh*v
            if clicked({xx-12,yy-12,24,24}) {
                graph.drag=i
                graph.grab=rl.GetMousePosition().y-yy
            }
            if graph.drag==i && rl.GetMouseDelta().y!=0 {
                handles[i]=clamp((bottom-rl.GetMousePosition().y+graph.grab)/gh,0,1)
                c.mode=3
                c.handles=handles
                yy=bottom-gh*handles[i]
            }
            rl.DrawLineEx(i==0 ? start : end,{xx,yy},1.5,TEXT)
            rl.DrawCircleV({xx,yy},8,ACCENT)
            rl.DrawCircleV({xx,yy},4,TEXT)
        }
    }
    prev := start
    for i in 1..=180 {
        u := f32(i)/180
        pt := rl.Vector2{left+gw*u,bottom-gh*key_progress(c,u)}
        if c.mode==2 && i==180 {
            rl.DrawLineEx(prev,{end.x,bottom},3,ACCENT)
            prev={end.x,bottom}
        }
        rl.DrawLineEx(prev,pt,3,ACCENT)
        prev=pt
    }
    if hovered({left,bottom-gh,gw,gh}) || graph.drag>=0 {
        u := clamp((rl.GetMousePosition().x-left)/gw,0,1)
        v := key_progress(c,u)
        xx,yy := left+gw*u,bottom-gh*v
        rl.DrawLineEx({xx,bottom},{xx,yy},1,MUTED)
        rl.DrawCircleV({xx,yy},4,TEXT)
        txt(fmt.ctprintf("Tempo %.0f%%   Progresso %.0f%%",100*u,100*v),x+w-230,y+21,FS_SM,TEXT)
    }
    key_diamond(start.x,start.y,TEXT)
    key_diamond(end.x,end.y,TEXT)
    hint: cstring = c.mode==2 ? "Mantém o valor até o próximo keyframe." : "Arraste as alças para cima ou para baixo."
    txt(hint,x+20,y+h-40,FS_SM,MUTED)
    if ui_btn({x+w-218,y+h-52,94,32},"Cancelar",false) do modal=.None
    if ui_btn({x+w-116,y+h-52,96,32},"Aplicar",true) {
        target := &segs[graph.si].anim.curves[graph.property]
        target.mode=c.mode
        target.handles=c.handles
        modal=.None
        history_tick()
    }
}
