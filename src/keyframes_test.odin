package main

import "core:testing"
import "core:os"
import "core:strings"
import "core:fmt"

@(test)
keyframes_roundtrip :: proc(t:^testing.T) {
    t_reset(); defer th_cleanup(); defer clear_proj_path()
    nclips=0
    src := new_text_clip("Animado",0.05,{255,255,255,255})
    i := add_seg(src,4,0,8,1)
    c := &segs[i].anim.curves[1]
    key_put(c,8,0.8)
    key_put(c,0,0.1)
    key_put(c,0,0)
    testing.expect(t,c.n==2 && t_feq(motion_seg_at(segs[i],6).px,0.2))
    c.mode=2
    testing.expect(t,key_eval(c,6,0)==0 && key_eval(c,8,0)==0.8)
    c.mode=1
    testing.expect(t,t_feq(key_eval(c,2,0),0.125))
    c.mode=3
    c.handles={0,1.0/3}
    testing.expect(t,t_feq(key_eval(c,2,0),0.05))
    history_baseline()
    testing.expect(t,split_seg_at(i,8))
    history_tick(); do_undo()
    testing.expect(t,nsegs==1 && segs[0].anim.offset==0)
    do_redo()
    testing.expect(t,nsegs==2 && segs[1].anim.offset==4)
    path := "keyframes_roundtrip.ovp"
    defer os.remove(path)
    saved := save_project_text()
    testing.expect(t,os.write_entire_file(path,transmute([]u8)saved)==nil && load_project(path))
    testing.expect(t,nsegs==2 && t_feq(motion_seg_at(segs[1],10).px,0.45))
}

@(test)
keyframes_pixels :: proc(t:^testing.T) {
    s:=Seg{dur=1,scale=1,opacity=1}
    for &c,i in s.anim.curves {
        key_put(&c,0,i==0 ? 0.5 : 0)
        end := [8]f32{1,0.25,0,90,1,0.05,0.1,0.2}
        key_put(&c,0.2,end[i])
        c.mode=1
        if i==4 {
            c.mode=3
            c.handles={0,1.0/3}
        }
    }
    b:=strings.builder_make(context.temp_allocator)
    strings.write_string(&b,"[1:v]format=rgba")
    export_color_filters(&b,s)
    key_filters(&b,s)
    x,y:=key_xy(s,"(main_w-overlay_w)/2","(main_h-overlay_h)/2")
    fmt.sbprintf(&b,"[fg];[0:v][fg]overlay=x='%s':y='%s':shortest=1,format=gray",x,y)
    graph:=strings.to_string(b)
    out,state,err:=exec_capture([]string{"ffmpeg","-v","error","-f","lavfi","-i","color=black:s=160x90:r=10:d=0.3","-f","lavfi","-i","color=white:s=16x16:r=10:d=0.3","-filter_complex",graph,"-pix_fmt","gray","-f","rawvideo","pipe:1"},merge=true)
    if !testing.expectf(t,err==nil && state.exit_code==0 && len(out)==3*160*90,"ffmpeg %s",string(out[:min(len(out),500)])) do return
    expected := [3]int{0,64,255}
    for frame in 0..<3 {
        v:=out[frame*160*90+45*160+80+20*frame]
        testing.expectf(t,abs(int(v)-expected[frame])<15,"frame %d got %d",frame,v)
    }
}

@(test)
keyframes_export_graph :: proc(t:^testing.T) {
    t_export_reset()
    defer history_clear()
    i:=add_seg(0,0,0,4)
    for &c,p in segs[i].anim.curves {
        key_put(&c,0,p==0 ? 1 : 0)
        key_put(&c,2,0.5)
    }
    for is_text in ([]bool{false,true}) {
        clips[0].is_text=is_text
        _,g:=t_build(t)
        for marker in ([]string{"rotate=","alpha(X,Y)","round(iw*","main_w","main_h"}) do testing.expect(t,strings.contains(g,marker),marker)
        if !is_text do testing.expect(t,strings.contains(g,"eq=brightness="))
    }
    clips[0].is_text=false
}

@(test)
timeline_key_edits :: proc(t:^testing.T) {
    t_reset(); defer th_cleanup()
    nclips=0
    src := new_text_clip("Teste",0.05,{255,255,255,255})
    i := add_seg(src,4,0,8,1)
    s := &segs[i]
    s.anim.offset=2
    c := &s.anim.curves[0]
    key_put(c,3,1)
    key_put(c,5,2)
    key_put(c,8,3)
    key_put(&s.anim.curves[1],5,0.2)
    history_baseline()
    k := key_retime(s,0,1,8)
    testing.expect(t,k==1 && c.points[k].t==5 && c.n==3)
    k=key_retime(s,0,k,20)
    testing.expect(t,k==2 && c.points[k]==KeyPoint{10,2} && c.points[1].t==8)
    k=key_retime(s,0,k,-1)
    testing.expect(t,k==0 && c.points[k]==KeyPoint{2,2} && c.points[1].t==3)
    history_tick()
    key_remove(s,0,0)
    key_remove(s,0,0)
    key_remove(s,0,0)
    testing.expect(t,c.n==0 && s.scale==3 && s.anim.curves[1].n==1)
    history_tick()
    do_undo()
    testing.expect(t,c.n==3 && c.points[0].t==2)
    do_undo()
    testing.expect(t,c.points[1]==KeyPoint{5,2})
}
