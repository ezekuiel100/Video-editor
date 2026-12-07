package main

import "core:testing"
import "core:strings"
import "core:fmt"
import "core:os"
import "core:thread"
import "base:intrinsics"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"

cutout_fixture :: proc(path: string) -> Cutout {
    c:=Cutout{w=8,h=8,frames=30,begin=10}
    copy(c.path[:],transmute([]u8)path)
    return c
}

@(test)
cutout_source_timing_history_split :: proc(t: ^testing.T) {
    t_reset(); defer history_clear()
    i:=add_seg(0,5,10,4,0)
    c:=cutout_fixture("C:/cache/test.gray")
    c.frames=120
    segs[i].cutout=c; segs[i].speed=2
    history_baseline()
    testing.expect(t,cutout_frame(c,9)==0,"pre-roll holds first mask")
    testing.expect(t,cutout_frame(c,11)==15,"time is measured in source seconds")
    testing.expect(t,cutout_frame(c,99)==119,"post-roll holds last mask")
    testing.expect(t,split_seg_at(i,7),"split analyzed clip")
    testing.expect(t,segs[1].cutout==c,"split retains immutable source masks")
    testing.expect(t,cutout_frame(segs[1].cutout,seg_local(1,7))==60,"right half starts four source seconds later at 2x")
    history_tick(); do_undo()
    testing.expect(t,nsegs==1 && segs[0].cutout==c,"undo restores analyzed clip")
    do_redo()
    testing.expect(t,nsegs==2 && segs[1].cutout==c,"redo retains masks")
    restored,ok:=cutout_parse(strings.fields("cutout 0 8 8 120 10.000000 0",context.temp_allocator),"C:/cache/test.gray")
    testing.expect(t,ok && restored==c,"project reader restores all metadata")
    detailed,detailed_ok:=cutout_parse(strings.fields("cutout 0 576 1024 120 10.000000 0",context.temp_allocator),"C:/cache/detail.gray")
    testing.expect(t,detailed_ok && detailed.w==576 && detailed.h==1024,"project reader accepts detailed masks")
    _,oversized_ok:=cutout_parse(strings.fields("cutout 0 1026 1024 120 10.000000 0",context.temp_allocator),"test.gray")
    testing.expect(t,!oversized_ok,"mask dimensions are still bounded")
    bad,valid:=cutout_parse(strings.fields("cutout 0 999999 8 120 10.0 0",context.temp_allocator),"test.gray")
    _=bad
    testing.expect(t,!valid,"malformed dimensions cannot allocate arbitrary memory")
    saved:=save_project_text()
    testing.expect(t,strings.contains(saved,"cutout 0 8 8 120 10.000000 0\nC:/cache/test.gray\n"),"save source-time metadata and full path")
}

@(test)
cutout_export_uses_alpha_and_source_offsets :: proc(t: ^testing.T) {
    t_export_reset(); defer history_clear()
    i:=add_seg(0,3,11,2,0)
    segs[i].cutout=cutout_fixture("C:/cache/test.gray")
    segs[i].speed=2; segs[i].cutout.invert=true
    args,graph:=t_build(t)
    testing.expect(t,strings.contains(graph,"trim=start=1.000000"),"mask offset is source in-point minus analyzed start")
    testing.expect(t,strings.contains(graph,"setpts=PTS/2.000000+3.000000/TB"),"mask uses same speed and timeline placement")
    testing.expect(t,strings.contains(graph,"alphamerge") && strings.contains(graph,"negate"),"composite alpha and inversion")
    found:=false
    for a in args do if a=="C:/cache/test.gray" do found=true
    testing.expect(t,found,"mask artifact is a separate ffmpeg input")
    testing.expect(t,export_seg_needs_compose(i),"direct concat must not discard cutout")
}

// Explicit opt-in: uses the installed runtime and may download the SAM 2 model.
when #config(CUTOUT_MODEL_TEST,false) {
    @(test)
    cutout_ai_process_roundtrip :: proc(t: ^testing.T) {
        t_reset(); defer history_clear()
        previous_dir:=EXE_DIR
        EXE_DIR,_=os.get_working_directory(context.temp_allocator)
        when #config(CUTOUT_PACKAGED_TEST,false) {
            EXE_DIR=fmt.tprintf("%s/dist/cutout-bundle",EXE_DIR)
        }
        defer EXE_DIR=previous_dir
        path:=fmt.tprintf("%s/cutout-ai-fixture.mp4",os.get_env("TEMP",context.temp_allocator))
        defer os.remove(path)
        _,state,e:=exec_capture([]string{"ffmpeg","-v","error","-y","-f","lavfi","-i","color=blue:s=256x256:d=0.2:r=15,drawbox=x=80:y=30:w=100:h=190:color=red:t=fill","-c:v","libx264",path})
        if !testing.expect(t,e==nil && state.exit_code==0,"create source video") do return
        clips[0].path=path; clips[0].vw=256; clips[0].vh=256
        i:=add_seg(0,0,0,0.2,0)
        selected=i
        previous_quality:=cutout_detailed
        defer cutout_detailed=previous_quality
        for mode in 0..<2 {
            detailed:=mode==1
            cutout_detailed=detailed
            cutout_arm(i)
            cutout_np=1; cutout_points[0]={0.5,0.5,1}
            cutout_start()
            if !testing.expect(t,cutout_thr!=nil,"inspector starts real worker") do return
            thread.join(cutout_thr)
            cutout_poll()
            artifact:=cutout_path(cutout_result)
            defer os.remove(artifact)
            defer os.remove(fmt.tprintf("%s.log",artifact))
            side:=detailed ? 1024 : 512
            testing.expect(t,cutout_valid(segs[i].cutout) && segs[i].cutout.frames==3 && segs[i].cutout.w==side,"AI result applied with requested quality")
            testing.expect(t,intrinsics.atomic_load(&cutout_progress)==100,"progress protocol reaches completion")
            data,err:=os.read_entire_file(artifact,context.temp_allocator)
            if !testing.expect(t,err==nil && len(data)==side*side*3,"all frames persisted at expected dimensions") do return
            testing.expect(t,data[(side/2)*side+side/2]>200 && data[10*side+10]<30,"selected rectangle retained, background removed")
        }
    }
}

when #config(CUTOUT_INTEGRATION_TEST,false) {
    @(test)
    cutout_ffmpeg_real_alpha :: proc(t: ^testing.T) {
        path:=fmt.tprintf("%s/cutout-alpha-test.gray",os.get_env("TEMP",context.temp_allocator))
        data: [8*8*30]u8
        for &v,j in data do v=j<8*8*15 ? 0 : 255
        if !testing.expect(t,os.write_entire_file(path,data[:])==nil,"write real mask fixture") do return
        defer os.remove(path)
        c:=cutout_fixture(path)
        s:=Seg{in_off=11,dur=0.25,speed=2,start=3}
        for inverse in ([]bool{false,true}) {
            c.invert=inverse
            b:=strings.builder_make(context.temp_allocator)
            strings.write_string(&b,"color=c=white:s=4x4:r=30:d=0.25,format=rgba,setpts=PTS+3/TB")
            cutout_export(&b,c,0,0,s,0,0,3,4,4,0.25,0.25,0.5,0.5)
            strings.write_string(&b,",alphaextract[out]")
            args:=[]string{"ffmpeg","-v","error","-f","rawvideo","-pixel_format","gray","-video_size","8x8","-framerate","15","-i",path,"-filter_complex",strings.to_string(b),"-map","[out]","-frames:v","1","-f","rawvideo","-pix_fmt","gray","pipe:1"}
            p,pipe,_,e:=spawn(args,stdout=true)
            if !testing.expect(t,e==nil,"start ffmpeg") do return
            result: [16]u8
            n,re:=os.read_at_least(pipe,result[:],16)
            os.close(pipe)
            state,we:=os.process_wait(p)
            testing.expect(t,re==nil && n==16 && we==nil && state.exit_code==0,"ffmpeg renders real alpha")
            for value in result do testing.expect(t,value==(inverse ? 0 : 255),"actual alpha matches selected source frame, crop and inversion")
        }
    }
}

when #config(PREVIEW_GPU_TEST,false) {
    @(test)
    cutout_preview_gpu_alpha :: proc(t: ^testing.T) {
        rl.SetConfigFlags({.WINDOW_HIDDEN})
        rl.InitWindow(64,64,"Cutout alpha test")
        defer { rl.CloseWindow(); rl.SetConfigFlags({}) }
        shader:=rl.LoadShaderFromMemory(nil,bulge_shader_source())
        if !testing.expect(t,shader.id!=0 && shader.id!=rlgl.GetShaderIdDefault(),"production shader compiles") do return
        defer rl.UnloadShader(shader)
        preview_fx_test_vec2(t,shader,"uv0",{0,0})
        preview_fx_test_vec2(t,shader,"uv1",{1,1})
        preview_fx_test_vec2(t,shader,"center",{0.5,0.5})
        for name in ([]cstring{"contrast","satur","aspect"}) do preview_fx_test_float(t,shader,name,1)
        preview_fx_test_float(t,shader,"cutoutEnabled",1)
        rect:=[4]f32{0,0,1,1}
        rl.SetShaderValue(shader,rl.GetShaderLocation(shader,"cutoutUV"),&rect,.VEC4)
        white:=rl.GenImageColor(64,64,rl.WHITE)
        defer rl.UnloadImage(white)
        source:=rl.LoadTextureFromImage(white)
        defer rl.UnloadTexture(source)
        im:=rl.GenImageColor(64,64,rl.BLACK)
        rl.ImageDrawRectangle(&im,0,0,32,64,rl.WHITE)
        mask:=rl.LoadTextureFromImage(im)
        rl.UnloadImage(im)
        defer rl.UnloadTexture(mask)
        target:=rl.LoadRenderTexture(64,64)
        defer rl.UnloadRenderTexture(target)
        for inverse in ([]f32{0,1}) {
            preview_fx_test_float(t,shader,"cutoutInvert",inverse)
            rl.BeginTextureMode(target)
            rl.ClearBackground(rl.BLACK)
            rl.BeginShaderMode(shader)
            rl.SetShaderValueTexture(shader,rl.GetShaderLocation(shader,"cutoutTex"),mask)
            rl.DrawTexture(source,0,0,rl.WHITE)
            rl.EndShaderMode()
            rl.EndTextureMode()
            result:=rl.LoadImageFromTexture(target.texture)
            left:=rl.GetImageColor(result,8,32).r
            right:=rl.GetImageColor(result,56,32).r
            testing.expectf(t,inverse==0 ? left==255 && right==0 : left==0 && right==255,"real GPU alpha invert=%f left=%d right=%d",inverse,left,right)
            rl.UnloadImage(result)
        }
    }
}
