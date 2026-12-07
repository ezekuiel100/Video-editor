package main

import "core:testing"
import "core:strings"
import "core:os"
import "core:thread"
import "core:fmt"

@(test)
motion_object_export_graph_integration :: proc(t: ^testing.T) {
    t_export_reset()
    defer history_clear()
    add_seg(0,0,0,6,0)
    clips[1].is_img=true; clips[1].src_audio=false
    obj:=add_seg(1,2,0,4,1)
    segs[obj].motion_n=2; segs[obj].motion_offset=1
    segs[obj].motion[0]={0,0,0}; segs[obj].motion[1]={5,0.4,0.2}
    for text in ([]bool{false,true}) {
        clips[1].is_text=text
        _,graph:=t_build(t)
        ox,oy:=export_overlay_xy(text ? 0 : segs[obj].px,text ? 0 : segs[obj].py,0,0,0,0,0,0,0,0)
        ox,oy=motion_seg_export(segs[obj],ox,oy)
        testing.expectf(t,strings.contains(graph,fmt.tprintf("overlay=x='%s':y='%s'",ox,oy)),"production graph includes trajectory (text=%v)",text)
    }
    clips[1].is_text=false
}

@(test)
motion_object_save_split_and_history :: proc(t: ^testing.T) {
    t_reset(); defer th_cleanup(); defer clear_proj_path()
    // Text media round trips without starting a decoder or requiring a window.
    nclips=0
    src := new_text_clip("Objeto",0.05,{255,255,255,255})
    i := add_seg(src,4,0,6,1)
    segs[i].px=0.1; segs[i].py= -0.1
    segs[i].motion_n=2
    segs[i].motion[0]={0,0,0}; segs[i].motion[1]={6,0.6,0.3}
    pos := motion_seg_at(segs[i],7)
    testing.expect(t,t_feq(pos.px,0.4) && t_feq(pos.py,0.05),"interpolated displacement plus placement")
    history_baseline()
    testing.expect(t,split_seg_at(i,7),"split tracked object")
    right := nsegs-1
    testing.expect(t,t_feq(motion_seg_at(segs[right],8).px,0.5),"right half keeps original trajectory clock")
    history_tick(); do_undo()
    testing.expect(t,nsegs==1 && segs[0].motion_n==2 && segs[0].motion_offset==0,"undo owns an independent trajectory")
    do_redo()
    testing.expect(t,nsegs==2 && segs[1].motion_offset==3,"redo restores split clock")
    path := "motion_object_roundtrip.ovp"
    defer os.remove(path)
    saved := save_project_text()
    testing.expect(t,strings.contains(saved,"segmotion 1 2 3.000000"),"save split trajectory")
    testing.expect(t,os.write_entire_file(path,transmute([]u8)saved)==nil && load_project(path),"load tracked text")
    testing.expect(t,nsegs==2 && t_feq(motion_seg_at(segs[1],8).px,0.5),"restored trajectory and offset")
    st.playhead=8
    motion_seg_remove(1)
    testing.expect(t,segs[1].motion_n==0 && t_feq(segs[1].px,0.5),"removing track holds current position")
}

@(test)
motion_object_ffmpeg_pixels :: proc(t: ^testing.T) {
    // Render a white 16px object on black; inspect its actual exported centroid.
    s := Seg{motion_n=2}
    s.motion[0]={0,-0.25,0}; s.motion[1]={2.0/15,0.25,0}
    ox,oy := export_overlay_xy(0,0,0,0,0,0,0,0,0,0)
    ox,oy = motion_seg_export(s,ox,oy)
    graph := fmt.tprintf("[0:v][1:v]overlay=x='%s':y='%s':shortest=1,format=gray",ox,oy)
    out,state,err := exec_capture([]string{"ffmpeg","-v","error","-f","lavfi","-i","color=black:s=160x90:r=15:d=0.2","-f","lavfi","-i","color=white:s=16x16:r=15:d=0.2","-filter_complex",graph,"-pix_fmt","gray","-f","rawvideo","pipe:1"})
    if !testing.expect(t,err==nil && state.exit_code==0 && len(out)==3*160*90,"export animated overlay") do return
    for frame in 0 ..< 3 {
        count,sum := 0,0
        for y in 0 ..< 90 do for x in 0 ..< 160 {
            if out[frame*160*90+y*160+x]>200 { count+=1; sum+=x }
        }
        testing.expectf(t,count==256 && abs(f32(sum)/f32(max(1,count))-(39.5+40*f32(frame)))<1,"frame %d follows the selected point",frame)
    }
    // Full capacity expressions must also run, via the same script path as export.
    s.motion_n=SEG_MOTION_MAX
    for i in 0 ..< s.motion_n do s.motion[i]={f32(i)/15, f32(i)/f32(s.motion_n)*0.4,0}
    ox,oy = motion_seg_export(s,"0","0")
    path := "motion_object_filter.ffscript"; defer os.remove(path)
    graph=fmt.tprintf("[0:v][1:v]overlay=x='%s':y='%s':shortest=1",ox,oy)
    testing.expect(t,os.write_entire_file(path,transmute([]u8)graph)==nil)
    log,stt,e := exec_capture([]string{"ffmpeg","-v","error","-f","lavfi","-i","color=black:s=160x90:r=15:d=0.2","-f","lavfi","-i","color=white:s=16x16:r=15:d=0.2","-filter_complex_script",path,"-f","null","-"},merge=true)
    testing.expectf(t,e==nil && stt.exit_code==0,"full trajectory exports: %s",string(log))
}

@(test)
motion_object_worker_apply_and_cancel :: proc(t: ^testing.T) {
    t_reset(); defer th_cleanup()
    pixels := make([]u8,320*180*15,context.temp_allocator)
    for f in 0 ..< 15 do for y in 65 ..< 115 do for x in 55 ..< 105 {
        pixels[f*320*180+y*320+x+2*f]=u8((x*137+y*71+x*y*13)%220+15)
    }
    raw := "motion_object.gray"; video := "motion_object.mkv"
    defer os.remove(raw); defer os.remove(video)
    testing.expect(t,os.write_entire_file(raw,pixels)==nil)
    log,state,err := exec_capture([]string{"ffmpeg","-y","-v","error","-f","rawvideo","-pixel_format","gray","-video_size","320x180","-framerate","15","-i",raw,"-c:v","ffv1",video},merge=true)
    if !testing.expectf(t,err==nil && state.exit_code==0,"fixture: %s",string(log)) do return
    clips[0].path=video; clips[0].vw=320; clips[0].vh=180
    add_seg(0,0,0,1,0)
    src := new_text_clip("Alvo",0.05,{255,255,255,255})
    obj := add_seg(src,0,0,1,1)
    proj_ar=16.0/9
    selected=obj; st.playhead=0
    motion_start(obj,-0.25,0)
    if !testing.expect(t,motion_thr!=nil,"start uses video below the selected text") do return
    thread.join(motion_thr); motion_poll()
    testing.expect(t,segs[obj].motion_n==15 && !motion_lost,"applies complete trajectory to object")
    pos := motion_seg_at(segs[obj],14.0/15)
    testing.expect(t,abs(pos.px-(-0.25+28.0/320))<0.01,"object follows target in canvas coordinates")
    before:=segs[obj]
    st.playhead=0
    motion_start(obj,-0.25,0); motion_cancel()
    thread.join(motion_thr); motion_poll()
    testing.expect(t,segs[obj]==before,"cancel preserves existing object trajectory")
    // Changes made while analyzing invalidate results rather than overwriting edits.
    motion_start(obj,-0.25,0)
    segs[obj].px+=0.1; before=segs[obj]
    thread.join(motion_thr); motion_poll()
    testing.expect(t,segs[obj]==before,"stale result does not overwrite placement")
    clips[0].path=""; motion_target= -1
}
