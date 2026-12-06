package main

import "core:testing"
import "core:strings"
import "core:fmt"
import "core:os"
import "core:thread"
import "core:math"

@(test)
motion_scale_and_occlusion_recovery :: proc(t: ^testing.T) {
    a,b: [160*120]u8
    draw :: proc(im: []u8,cx,cy,scale: f32) {
        for y in 0 ..< 120 do for x in 0 ..< 160 {
            u,v:=(f32(x)-cx)/scale,(f32(y)-cy)/scale
            if abs(u)>25 || abs(v)>25 do continue
            im[y*160+x]=u8(clamp(125+50*math.sin(u*0.22)+45*math.cos(v*0.31)+20*math.sin((u+v)*0.13),0,255))
        }
    }
    draw(a[:],60,60,1); draw(b[:],83,44,0.9)
    tr: MotionTracker
    testing.expect(t,motion_tracker_init(&tr,a[:],160,120,60,60,20),"initial textured reference")
    anchor:=tr.anchor
    blank: [160*120]u8
    for _ in 0 ..< 6 do testing.expect(t,!motion_tracker_step(&tr,blank[:],160,120),"occlusion is not learned as target")
    testing.expect(t,tr.anchor==anchor && tr.x==60 && tr.y==60,"keep last reliable reference and position")
    testing.expect(t,motion_tracker_step(&tr,b[:],160,120),"reacquire moved and scaled target")
    testing.expectf(t,abs(tr.x-83)<3 && abs(tr.y-44)<3,"correct recovered position %.2f %.2f",tr.x,tr.y)
    testing.expect(t,tr.misses==0,"clear uncertainty on recovery")
}

// Optional local footage regression. The media stays outside the repository.
when #config(MOTION_REGRESSION_VIDEO, "") != "" {
    @(test)
    motion_local_footage :: proc(t: ^testing.T) {
        motion_original=FxSeg{kind=FX_BLUR_PART,cx= -0.1208,cy=0.0711,radius=0.1343,dur=33.05}
        motion_result=motion_original
        motion_path=#config(MOTION_REGRESSION_VIDEO, "")
        motion_w=320; motion_h=640; motion_source=0; motion_begin=0; motion_duration=33.05; motion_speed=1
        motion_stop=false; motion_done=false; motion_lost=false; motion_frames=0
        worker:=thread.create_and_start(motion_worker)
        thread.join(worker); thread.destroy(worker)
        end:=motion_result.motion[motion_result.motion_n-1].t
        testing.expectf(t,!motion_lost && end>32.9,"entire clip, including the old 4.2s and 30s stops: end=%.3f frames=%d",end,motion_frames)
        b: strings.Builder; defer strings.builder_destroy(&b)
        for q in motion_result.motion[:motion_result.motion_n] do fmt.sbprintf(&b,"%.6f %.6f %.6f\n",q.t,q.x,q.y)
        testing.expect(t,os.write_entire_file(".ankyus/motion-native-keys.txt",transmute([]u8)strings.to_string(b))==nil,"regression trajectory")
        motion_path=""
    }
}

@(test)
motion_translation_and_loss :: proc(t: ^testing.T) {
    a: [80*60]u8; b: [80*60]u8
    for y in 10 ..< 50 do for x in 10 ..< 65 {
        v := u8((x*137+y*71+x*y*13)%220+15)
        a[y*80+x] = v; b[(y+3)*80+x+5] = v
    }
    x, y, ok := motion_match(a[:],b[:],80,60,35,30,10)
    testing.expect(t, ok && x == 40 && y == 33, "tracks translation")
    blank: [80*60]u8
    _, _, lost := motion_match(a[:],blank[:],80,60,35,30,10)
    testing.expect(t, !lost, "rejects occlusion")
    _, _, flat := motion_match(blank[:],blank[:],80,60,35,30,10)
    testing.expect(t, !flat, "rejects textureless regions")
}

@(test)
motion_full_track_correction :: proc(t: ^testing.T) {
    e: FxSeg
    for i in 0 ..< MOTION_MAX do motion_put(&e,{f32(i)/15,0,0})
    motion_put(&e,{5.01,0.2,0.1})
    testing.expect(t,e.motion_n==MOTION_MAX && motion_at(e,5.01).cx==0.2,"full track still accepts a correction")
    for i in 1 ..< e.motion_n do testing.expect(t,e.motion[i].t>e.motion[i-1].t,"keys remain sorted")
}

@(test)
motion_keys_save_history :: proc(t: ^testing.T) {
    t_reset()
    nfx = 1; fxsegs[0] = FxSeg{kind=FX_BLUR_PART,start=4,dur=3,track=1}
    e := &fxsegs[0]
    motion_put(e,{2,0.4,0.2}); motion_put(e,{0,-0.4,-0.2})
    at := motion_at(e^,5)
    testing.expect(t, abs(at.cx) < 0.0001 && abs(at.cy) < 0.0001, "interpolates relative to effect start")
    motion_put(e,{1,0.1,0.1}); motion_put(e,{1,0.2,0.1})
    testing.expect(t,e.motion_n==3 && motion_at(e^,5).cx==0.2,"manual correction replaces key")
    history_baseline()
    motion_put(e,{1,0.3,0.1}); history_tick(); do_undo()
    testing.expect(t,fxsegs[0].motion[1].x==0.2,"undo restores keys by value")
    saved := save_project_text()
    testing.expect(t, strings.contains(saved,"motion 0 3\n"),"saves trajectory")
    // Empty media list makes this a project round trip without import threads.
    nclips = 0; nsegs = 0
    project := save_project_text()
    path := "motion_roundtrip_test.ovp"
    testing.expect(t, os.write_entire_file(path, transmute([]u8)project) == nil, "write project")
    defer os.remove(path)
    testing.expect(t, load_project(path), "load tracking project")
    testing.expect(t, nfx == 1 && fxsegs[0].motion_n == 3 && abs(motion_at(fxsegs[0],5).cx-0.2)<0.0001, "trajectory survives round trip")
    history_clear(); clear_proj_path(); nfx=0
}

@(test)
motion_worker_video :: proc(t: ^testing.T) {
    // Textured target translates two pixels per sample; decode real FFV1 media.
    pixels := make([]u8,160*90*15,context.temp_allocator)
    for f in 0 ..< 15 do for y in 30 ..< 60 do for x in 25 ..< 55 {
        pixels[f*160*90+y*160+x+2*f] = u8((x*137+y*71+x*y*13)%220+15)
    }
    raw := "motion_worker_test.gray"; video := "motion_worker_test.mkv"
    testing.expect(t,os.write_entire_file(raw,pixels)==nil,"write synthetic frames")
    defer os.remove(raw); defer os.remove(video)
    out,state,err := exec_capture([]string{"ffmpeg","-y","-v","error","-f","rawvideo","-pixel_format","gray","-video_size","160x90","-framerate","15","-i",raw,"-c:v","ffv1",video},merge=true)
    if !testing.expectf(t,err==nil && state.exit_code==0,"generate video: %s",string(out)) do return
    motion_original = FxSeg{kind=FX_BLUR_PART,cx= -0.25,cy=0,radius=0.1}
    motion_result = motion_original
    motion_path = video; motion_w=160; motion_h=90
    motion_source=0; motion_begin=0; motion_duration=1; motion_speed=1
    motion_stop=false; motion_done=false; motion_lost=false; motion_frames=0
    worker := thread.create_and_start(motion_worker)
    thread.join(worker); thread.destroy(worker)
    testing.expectf(t,motion_frames==15 && !motion_lost,"tracked all frames: %d",motion_frames)
    last := motion_at(motion_result,14.0/15)
    testing.expectf(t,abs(last.cx-(-0.25+28.0/160))<0.01,"target displacement: %.4f",last.cx)
    motion_path=""
}

// Real FFmpeg validates expression escaping and both animated mask shapes.
@(test)
motion_ffmpeg_masks :: proc(t: ^testing.T) {
    for shape in 0 ..< 2 {
        e := FxSeg{kind=FX_BLUR_PART,amount=0.5,radius=0.15,angle=f32(shape)}
        for i in 0 ..< MOTION_MAX do motion_put(&e,{f32(i)/15,-0.3+f32(i)/f32(MOTION_MAX)*0.6,0})
        b: strings.Builder
        defer strings.builder_destroy(&b)
        motion_export(&b,e,0,160,90)
        // Script avoids Windows' command-line length limit, as production does.
        path := fmt.tprintf("motion_mask_test_%d.ffscript",shape)
        testing.expect(t,os.write_entire_file(path,transmute([]u8)strings.to_string(b)) == nil,"write filter script")
        defer os.remove(path)
        out,state,err := exec_capture([]string{"ffmpeg","-v","error","-f","lavfi","-i","testsrc2=s=160x90:r=15:d=0.2","-filter_complex_script",path,"-f","null","-"},merge=true)
        testing.expectf(t,err==nil && state.exit_code==0,"animated mask runs in ffmpeg: %s",string(out))
    }
}

@(test)
motion_export_pixels_follow_keys :: proc(t: ^testing.T) {
    // Static fine pattern: blur must change only the moving mask, at both times.
    input := "nullsrc=s=160x90:r=15:d=0.2,geq=lum='mod(X+Y,2)*200+20':cb=128:cr=128"
    base,bs,be := exec_capture([]string{"ffmpeg","-v","error","-f","lavfi","-i",input,"-pix_fmt","gray","-f","rawvideo","pipe:1"})
    if !testing.expect(t,be==nil && bs.exit_code==0 && len(base)==3*160*90,"reference frames") do return
    for shape in 0 ..< 2 {
        e := FxSeg{kind=FX_BLUR_PART,radius=0.15,amount=0.7,angle=f32(shape)}
        motion_put(&e,{0,-0.3,0}); motion_put(&e,{2.0/15,0.3,0})
        b: strings.Builder; defer strings.builder_destroy(&b)
        motion_export(&b,e,0,160,90)
        out,stt,err := exec_capture([]string{"ffmpeg","-v","error","-f","lavfi","-i",input,"-filter_complex",strings.to_string(b),"-pix_fmt","gray","-f","rawvideo","pipe:1"})
        if !testing.expect(t,err==nil && stt.exit_code==0 && len(out)==len(base),"animated frames") do continue
        for frame in ([]int{0,2}) {
            center := frame==0 ? 32 : 128
            other := frame==0 ? 128 : 32
            change, untouched := 0,0
            for yy in 40 ..< 50 do for xx in -5 ..< 5 {
                a := frame*160*90+yy*160+center+xx
                b := frame*160*90+yy*160+other+xx
                change += abs(int(out[a])-int(base[a]))
                untouched += abs(int(out[b])-int(base[b]))
            }
            testing.expectf(t,change>5000 && untouched<500,"shape %d frame %d: blur follows target (%d vs %d)",shape,frame,change,untouched)
        }
    }
}
