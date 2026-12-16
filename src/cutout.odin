package main

import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:thread"
import "core:time"
import win "core:sys/windows"

// Immutable external masks; paths are value-owned for history, split and copy.
Cutout :: struct {
    path: [768]u8,
    w, h, frames: int,
    begin: f32,
    invert: bool,
}
cutout_path :: proc(c: Cutout) -> string {
    n := 0
    for n < len(c.path) && c.path[n] != 0 do n += 1
    path:=c.path
    return strings.clone(string(path[:n]),context.temp_allocator)
}
cutout_valid :: proc(c: Cutout) -> bool {
    return c.w > 0 && c.w <= 1024 && c.h > 0 && c.h <= 1024 && c.frames > 0 && c.frames < 10000000 && c.begin >= 0 && c.begin < 1e8 && c.path[0] != 0
}
cutout_parse :: proc(toks: []string,path: string) -> (c: Cutout,ok: bool) {
    if len(toks)!=7 || len(path)>=len(c.path) do return
    c={w=strconv.parse_int(toks[2]) or_else 0,h=strconv.parse_int(toks[3]) or_else 0,frames=strconv.parse_int(toks[4]) or_else 0,begin=strconv.parse_f32(toks[5]) or_else -1,invert=toks[6]=="1"}
    copy(c.path[:],transmute([]u8)path)
    return c,cutout_valid(c)
}
cutout_frame :: proc(c: Cutout, source: f32) -> int {
    return clamp(int(math.floor((source-c.begin)*15+0.0001)), 0, max(0,c.frames-1))
}

cutout_pick: int = -1
cutout_points: [32][3]f32
cutout_np: int
cutout_thr: ^thread.Thread
cutout_done, cutout_stop, cutout_ok: bool
cutout_job: win.HANDLE
cutout_progress: i32
cutout_si: int
cutout_original: Seg
cutout_result: Cutout
cutout_source, cutout_python, cutout_script, cutout_args: string
cutout_duration: f32
cutout_detailed, cutout_run_detailed: bool

cutout_cancel :: proc() {
    cutout_pick = -1
    if cutout_thr != nil {
        intrinsics.atomic_store(&cutout_stop,true)
        if cutout_job != nil do TerminateJobObject(cutout_job,1)
    }
}
cutout_eligible :: proc(i: int) -> bool {
    if i < 0 || i >= nsegs || !seg_ready(i) || seg_audio_like(i) || track_locked[segs[i].track] do return false
    c := seg_src(i)
    return !c.is_img && !c.is_text && !c.is_caps
}
cutout_arm :: proc(i: int) {
    if !cutout_eligible(i) do return
    if segs[i].zoom_anim || bulge_active(segs[i]) {
        set_toast("Recorte IA: desative Pan & Zoom e distorcao antes de analisar"); return
    }
    cutout_pick=i; cutout_np=0; motion_pick=-1; src_preview=-1; crop_mode=false
    st.playing=false; st.playhead=segs[i].start
    set_toast("Clique no alvo. Shift+clique exclui partes. Depois clique Analisar trecho.")
}

// Inverse of the normal preview fit/placement, in original source coordinates.
cutout_point :: proc(i: int, m: rl.Vector2) -> (x,y: f32, ok: bool) {
    s := motion_seg_at(segs[i],st.playhead)
    c := seg_src(i)
    cx,cy,cw,ch := seg_crop_at(i,st.playhead)
    sw,sh := cw*f32(c.vw),ch*f32(c.vh)
    if sw<=0 || sh<=0 || g_frame.width<=0 || g_frame.height<=0 do return
    fit := min(g_frame.width/sw,g_frame.height/sh)*(s.scale<=0 ? f32(1) : s.scale)
    dx := m.x-(g_frame.x+g_frame.width/2+s.px*g_frame.width)
    dy := m.y-(g_frame.y+g_frame.height/2+s.py*g_frame.height)
    a := s.rot*math.PI/180
    u := (dx*math.cos(a)+dy*math.sin(a))/(sw*fit)+0.5
    v := (-dx*math.sin(a)+dy*math.cos(a))/(sh*fit)+0.5
    return cx+u*cw,cy+v*ch,u>=0 && u<=1 && v>=0 && v<=1
}
cutout_update :: proc() -> bool {
    cutout_poll()
    if cutout_pick<0 do return false
    if modal!=.None || selected!=cutout_pick || !cutout_eligible(cutout_pick) || rl.IsKeyPressed(.ESCAPE) {
        cutout_pick=-1; return false
    }
    st.playing=false; st.playhead=segs[cutout_pick].start
    if rl.IsMouseButtonPressed(.LEFT) && rl.CheckCollisionPointRec(rl.GetMousePosition(),g_frame) && !rl.CheckCollisionPointRec(rl.GetMousePosition(),g_insp_card) {
        x,y,ok := cutout_point(cutout_pick,rl.GetMousePosition())
        if ok && cutout_np<len(cutout_points) {
            label := rl.IsKeyDown(.LEFT_SHIFT) || rl.IsKeyDown(.RIGHT_SHIFT) ? f32(0) : f32(1)
            cutout_points[cutout_np]={x,y,label}; cutout_np+=1
            set_toast(cs(fmt.tprintf("%d ponto(s). Clique em Analisar trecho na aba IA.",cutout_np)))
        }
        return true
    }
    return false
}
cutout_start :: proc() {
    i := cutout_pick
    if cutout_thr!=nil || !cutout_eligible(i) do return
    positive := false
    for q in cutout_points[:cutout_np] do if q[2]>0 do positive=true
    if !positive { set_toast("Clique primeiro dentro da pessoa ou objeto"); return }
    packaged_python:=fmt.tprintf("%s\\cutout-runtime\\python.exe",EXE_DIR)
    cutout_python=strings.clone(os.exists(packaged_python) ? packaged_python : fmt.tprintf("%s\\.cutout-runtime\\Scripts\\python.exe",EXE_DIR))
    cutout_script=strings.clone(fmt.tprintf("%s\\cutout\\worker.py",EXE_DIR))
    if !os.exists(cutout_python) || !os.exists(cutout_script) {
        delete(cutout_python); delete(cutout_script)
        set_toast("Motor IA ausente: reinstale o editor (fonte: setup-cutout.ps1)"); return
    }
    cutout_si=i; cutout_original=segs[i]
    cutout_run_detailed=cutout_detailed
    c:=seg_src(i)
    ar:=f32(c.vw)/max(f32(1),f32(c.vh))
    side:=cutout_run_detailed ? 1024 : 512
    w:=ar>=1 ? side : max(2,int(f32(side)*ar)/2*2)
    h:=ar>=1 ? max(2,int(f32(side)/ar)/2*2) : side
    cutout_result={w=w,h=h,begin=segs[i].in_off}
    base:=fmt.tprintf("%s\\OdinVideoEditor\\cutout",os.get_env("LOCALAPPDATA",context.temp_allocator))
    _=os.make_directory_all(base)
    path:=fmt.tprintf("%s\\%d_%d.gray",base,win.GetCurrentProcessId(),time.tick_now()._nsec)
    if len(path)>=len(cutout_result.path) { set_toast("Caminho do cache longo demais"); return }
    copy(cutout_result.path[:],transmute([]u8)path)
    cutout_source=strings.clone(c.path)
    cutout_duration=segs[i].dur*seg_speed(i)
    b:=strings.builder_make(context.temp_allocator)
    for q,j in cutout_points[:cutout_np] {
        if j>0 do strings.write_string(&b,";")
        fmt.sbprintf(&b,"%.7f,%.7f,%d",q[0],q[1],int(q[2]))
    }
    cutout_args=strings.clone(strings.to_string(b))
    cutout_progress=0; cutout_done=false; cutout_stop=false; cutout_ok=false
    cutout_job=make_kill_job()
    if cutout_job==nil {
        delete(cutout_source); delete(cutout_python); delete(cutout_script); delete(cutout_args)
        set_toast("Falha ao preparar o processo de recorte IA"); return
    }
    cutout_pick=-1
    cutout_thr=thread.create_and_start(cutout_worker)
    set_toast("Recorte IA: preparando modelo e analisando.")
}
cutout_worker :: proc() {
    defer intrinsics.atomic_store(&cutout_done,true)
    context.allocator=context.temp_allocator
    defer free_all(context.temp_allocator)
    if intrinsics.atomic_load(&cutout_stop) do return
    path:=cutout_path(cutout_result)
    args:=[]string{cutout_python,"-B",cutout_script,"--input",cutout_source,"--output",path,"--ffmpeg","ffmpeg","--width",fmt.tprintf("%d",cutout_result.w),"--height",fmt.tprintf("%d",cutout_result.h),"--begin",fmt.tprintf("%.6f",cutout_result.begin),"--duration",fmt.tprintf("%.6f",cutout_duration),"--points",cutout_args,"--quality",cutout_run_detailed ? "detailed" : "fast"}
    p,pipe,_,err:=spawn(args,stdout=true)
    if err!=nil do return
    defer os.close(pipe)
    if !AssignProcessToJobObject(cutout_job,win.HANDLE(p.handle)) {
        win.TerminateProcess(win.HANDLE(p.handle),1)
        _,_=os.process_wait(p)
        return
    }
    if intrinsics.atomic_load(&cutout_stop) do win.TerminateProcess(win.HANDLE(p.handle),1)
    line: [64]u8
    n:=0
    for {
        ch: [1]u8
        count,_:=os.read(pipe,ch[:])
        if count!=1 do break
        if ch[0]==10 {
            if value,ok:=strconv.parse_int(strings.trim_space(string(line[:n]))); ok do intrinsics.atomic_store(&cutout_progress,i32(clamp(value,0,100)))
            n=0
        } else if n<len(line) { line[n]=ch[0]; n+=1 }
    }
    state,e:=os.process_wait(p)
    if e!=nil || state.exit_code!=0 || intrinsics.atomic_load(&cutout_stop) do return
    f,fe:=os.open(path)
    if fe!=nil do return
    defer os.close(f)
    size,_:=os.seek(f,0,.End)
    pixels:=i64(cutout_result.w*cutout_result.h)
    if size<=0 || size%pixels!=0 do return
    cutout_result.frames=int(size/pixels)
    cutout_ok=true
}
cutout_poll :: proc() {
    if cutout_thr==nil || !intrinsics.atomic_load(&cutout_done) do return
    thread.join(cutout_thr); thread.destroy(cutout_thr); cutout_thr=nil
    if cutout_job!=nil { win.CloseHandle(cutout_job); cutout_job=nil }
    delete(cutout_source); delete(cutout_python); delete(cutout_script); delete(cutout_args)
    if intrinsics.atomic_load(&cutout_stop) {
        _=os.remove(cutout_path(cutout_result))
        _=os.remove(fmt.tprintf("%s.partial",strings.trim_suffix(cutout_path(cutout_result),".gray")))
        set_toast("Recorte IA cancelado"); return
    }
    if !cutout_ok { set_toast(cs(fmt.tprintf("Falha no recorte IA. Detalhes: %s.log",cutout_path(cutout_result)))); return }
    if cutout_si>=nsegs || segs[cutout_si]!=cutout_original {
        _=os.remove(cutout_path(cutout_result))
        set_toast("Clipe alterado durante a analise; recorte descartado"); return
    }
    segs[cutout_si].cutout=cutout_result; dirty=true
    set_toast("Recorte IA aplicado. Coloque o novo fundo na trilha inferior.")
}

cutout_markers :: proc(i: int,cx,cy,dw,dh,angle,crx,cry,crw,crh: f32) {
    if cutout_pick!=i do return
    a:=angle*math.PI/180
    for q in cutout_points[:cutout_np] {
        x:=((q[0]-crx)/crw-0.5)*dw
        y:=((q[1]-cry)/crh-0.5)*dh
        p:=rl.Vector2{cx+x*math.cos(a)-y*math.sin(a),cy+x*math.sin(a)+y*math.cos(a)}
        color:=q[2]>0 ? rl.GREEN : rl.RED
        rl.DrawCircleV(p,5,color)
        rl.DrawCircleLinesV(p,6,rl.WHITE)
    }
}

// Preview-only status: never enters the compositor used by screenshots/exports.
cutout_analysis_overlay :: proc(frame: rl.Rectangle) {
    if cutout_thr==nil || src_preview>=0 || crop_mode || cutout_si<0 || cutout_si>=nsegs do return
    s:=segs[cutout_si]
    if s!=cutout_original || track_hidden[s.track] || st.playhead<s.start || st.playhead>=s.start+s.dur do return
    if seg_on_track_at(s.track,st.playhead)!=cutout_si || frame.width<70 || frame.height<80 do return
    pct:=clamp(intrinsics.atomic_load(&cutout_progress),0,100)
    stopping:=intrinsics.atomic_load(&cutout_stop)
    w:=min(f32(288),frame.width-20)
    h:=f32(70)
    box:=rl.Rectangle{frame.x+(frame.width-w)/2,frame.y+frame.height-h-12,w,h}
    rl.DrawRectangleRounded(box,0.18,8,rl.Color{18,20,24,230})
    rl.DrawRectangleRoundedLinesEx(box,0.18,8,1,alpha(ACCENT,100))
    center:=rl.Vector2{box.x+25,box.y+26}
    angle:=f32(rl.GetTime()*220)
    rl.DrawRing(center,7,9,0,360,32,alpha(rl.WHITE,35))
    rl.DrawRing(center,7,9,angle,angle+250,24,ACCENT)
    if w>=210 {
        label:=stopping ? cstring("Cancelando...") : cstring("Analisando recorte IA")
        txt(label,box.x+43,box.y+12,FS_SM,rl.WHITE)
        txt(cs(fmt.tprintf("%d%%",pct)),box.x+w-40,box.y+12,FS_SM,ACCENT)
        detail:=pct==0 ? cstring("Preparando modelo...") : cstring("Acompanhando o alvo no video")
        if stopping do detail="Aguarde o encerramento"
        txt(detail,box.x+43,box.y+31,FS_XS,alpha(rl.WHITE,170))
    } else if w>=100 {
        txt(cs(fmt.tprintf("IA: %d%%",pct)),box.x+43,box.y+20,FS_SM,rl.WHITE)
    }
    bar:=rl.Rectangle{box.x+12,box.y+h-13,w-24,3}
    rl.DrawRectangleRec(bar,alpha(rl.WHITE,35))
    if pct>0 {
        rl.DrawRectangleRec({bar.x,bar.y,bar.width*f32(pct)/100,bar.height},ACCENT)
    } else {
        // Indeterminate while loading the model; the percentage remains real.
        pulse:=(math.sin(f32(rl.GetTime()*2))+1)/2
        rl.DrawRectangleRec({bar.x+pulse*bar.width*0.75,bar.y,bar.width*0.25,bar.height},ACCENT)
    }
}

draw_cutout_panel :: proc(r: rl.Rectangle) {
    x, y := r.x + 14, r.y + 14
    w := min(f32(400), r.width - 28)
    txt("Recorte por IA", x, y, FS_LG, TEXT)
    y += 30
    if cutout_thr!=nil {
        txt(cs(fmt.tprintf("Analisando: %d%%",intrinsics.atomic_load(&cutout_progress))),x,y,FS_XS,MUTED); y+=22
        if ui_btn({x,y,w,28},"Cancelar análise",false) do cutout_cancel()
        return
    }
    if !cutout_eligible(selected) {
        txt("Selecione um vídeo na timeline.", x,y,FS_MD,MUTED)
        txt("A faixa precisa estar desbloqueada.", x,y+22,FS_SM,MUTED)
        return
    }
    s := &segs[selected]
    txt(elide(seg_src(selected).name, FS_MD, w), x,y,FS_MD,MUTED)
    y += 26
    txt("Qualidade da próxima análise",x,y,FS_SM,MUTED); y+=20
    half:=(w-6)/2
    if ui_btn({x,y,half,26},"Rápida",!cutout_detailed) do cutout_detailed=false
    if ui_btn({x+half+6,y,half,26},"Detalhada",cutout_detailed) do cutout_detailed=true
    y+=32
    if cutout_detailed { txt("Maior precisão, análise mais lenta",x,y,FS_XS,MUTED); y+=20 }
    if cutout_pick==selected {
        txt(cs(fmt.tprintf("%d pontos | Shift: excluir",cutout_np)),x,y,FS_XS,MUTED); y+=22
        if ui_btn({x,y,w,28},"Analisar trecho",false) do cutout_start()
        y+=34
        if ui_btn({x,y,w,26},"Cancelar escolha",false) do cutout_pick=-1
        return
    }
    if ui_btn({x,y,w,28},cutout_valid(s.cutout) ? "Refazer recorte IA" : "Recortar pessoa / objeto",false) do cutout_arm(selected)
    y+=36
    if cutout_valid(s.cutout) {
        if !os.exists(cutout_path(s.cutout)) { txt("Cache ausente. Refaça o recorte.",x,y,FS_XS,MUTED); y+=22 }
        if ui_btn({x,y,w,26},s.cutout.invert ? "Inverter: ligado" : "Inverter recorte",s.cutout.invert) { s.cutout.invert=!s.cutout.invert; dirty=true }
        y+=32
        if ui_btn({x,y,w,26},"Remover recorte IA",false) { s.cutout={}; dirty=true }
        y+=34
    }
}

CutoutTexture :: struct { path: [768]u8, frame: int, tex: rl.Texture2D, pixels: []u8 }
cutout_tex: [MAX_SEGS]CutoutTexture
cutout_loc_tex,cutout_loc_enabled,cutout_loc_uv,cutout_loc_invert: i32

cutout_upload :: proc(i: int,t: f32,crop: [4]f32) {
    c:=segs[i].cutout
    enabled:=f32(0)
    defer rl.SetShaderValue(bulge_shader,cutout_loc_enabled,&enabled,.FLOAT)
    if !cutout_valid(c) || cutout_pick==i do return
    entry:=&cutout_tex[i]
    frame:=cutout_frame(c,seg_local(i,t))
    if entry.path!=c.path || entry.frame!=frame || entry.tex.id==0 {
        f,err:=os.open(cutout_path(c))
        if err!=nil do return
        defer os.close(f)
        size:=c.w*c.h
        if len(entry.pixels)!=size || entry.tex.width!=i32(c.w) || entry.tex.height!=i32(c.h) {
            if entry.tex.id!=0 do rl.UnloadTexture(entry.tex)
            delete(entry.pixels); entry.pixels=make([]u8,size); entry.tex={}
        }
        n,e:=os.read_at(f,entry.pixels,i64(frame*size))
        if e!=nil || n!=size do return
        // Flush queued draws before changing a shared shader/texture.
        rlgl.DrawRenderBatchActive()
        if entry.tex.id==0 {
            im:=rl.Image{data=raw_data(entry.pixels),width=i32(c.w),height=i32(c.h),mipmaps=1,format=.UNCOMPRESSED_GRAYSCALE}
            entry.tex=rl.LoadTextureFromImage(im); rl.SetTextureFilter(entry.tex,.BILINEAR)
        } else { rl.UpdateTexture(entry.tex,raw_data(entry.pixels)) }
        entry.path=c.path; entry.frame=frame
    }
    enabled=1
    rect:=crop
    inv:=c.invert ? f32(1) : f32(0)
    rl.SetShaderValueTexture(bulge_shader,cutout_loc_tex,entry.tex)
    rl.SetShaderValue(bulge_shader,cutout_loc_uv,&rect,.VEC4)
    rl.SetShaderValue(bulge_shader,cutout_loc_invert,&inv,.FLOAT)
}

// Alpha is applied after color filters, before geometric masks and rotation.
cutout_export :: proc(b: ^strings.Builder,c: Cutout,input,vc: int,sg: Seg,hd,tl,start: f32,w,h: int,cx,cy,cw,ch: f32) {
    sp:=sg.speed<=0 ? f32(1) : sg.speed
    relative:=sg.in_off-hd*sp-c.begin
    span:=(sg.dur+hd+tl)*sp
    lo:=max(f32(0),relative)
    lead:=max(f32(0),-relative)
    // Start beyond cache end uses the last analyzed frame, like the preview.
    lo=min(lo,f32(max(0,c.frames-1))/15)
    fmt.sbprintf(b,"[coRGB%d];[%d:v]trim=start=%.6f,setpts=PTS-STARTPTS",vc,input,lo)
    if lead>0 do fmt.sbprintf(b,",tpad=start_mode=clone:start_duration=%.6f",lead)
    fmt.sbprintf(b,",tpad=stop_mode=clone:stop_duration=%.6f,trim=duration=%.6f,setpts=PTS/%.6f+%.6f/TB",span,span,sp,start)
    if cw<0.99999 || ch<0.99999 || cx>0 || cy>0 do fmt.sbprintf(b,",crop=iw*%.6f:ih*%.6f:iw*%.6f:ih*%.6f",cw,ch,cx,cy)
    fmt.sbprintf(b,",scale=%d:%d:flags=bilinear,format=gray",w,h)
    if c.invert do strings.write_string(b,",negate")
    fmt.sbprintf(b,"[coMask%d];[coRGB%d][coMask%d]alphamerge",vc,vc,vc)
}
