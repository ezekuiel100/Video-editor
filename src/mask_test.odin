package main

import "core:testing"
import "core:strings"
import "core:fmt"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"

@(test)
mask_project_history_split :: proc(t: ^testing.T) {
    t_reset(); defer history_clear()
    i := add_seg(0,0,0,6,0)
    original := ClipMask{kind=2,x=0.12,y=-0.08,w=0.4,h=0.7,feather=0.25,invert=true}
    segs[i].mask = original
    saved := save_project_text()
    parsed,ok := parse_project_text(saved)
    testing.expect(t,ok && parsed.nseg==1,"parse saved mask")
    restored: Seg
    seg_apply_ovp_fields(&restored,parsed.fields[0])
    testing.expect(t,restored.mask==original,"all mask fields survive project save/load")
    legacy: [OVP_SEG_N]f32
    seg_apply_ovp_fields(&restored,legacy)
    testing.expect(t,restored.mask.kind==0,"legacy project has no mask")
    history_baseline()
    segs[i].mask.invert=false
    history_tick(); do_undo()
    testing.expect(t,segs[i].mask==original,"undo restores mask")
    do_redo()
    testing.expect(t,!segs[i].mask.invert,"redo restores mask change")
    testing.expect(t,split_seg_at(i,3),"split masked clip")
    testing.expect(t,segs[1].mask==segs[0].mask,"both halves retain mask")
}

when #config(PREVIEW_GPU_TEST, false) {
    @(test)
    mask_preview_gpu :: proc(t: ^testing.T) {
        rl.SetConfigFlags({.WINDOW_HIDDEN})
        rl.InitWindow(100,100,"Mask preview test")
        defer { rl.CloseWindow(); rl.SetConfigFlags({}) }
        shader := rl.LoadShaderFromMemory(nil,bulge_shader_source())
        if !testing.expect(t,shader.id!=0 && shader.id!=rlgl.GetShaderIdDefault(),"compile production mask shader") do return
        defer rl.UnloadShader(shader)
        old_rect,old_opts := mask_loc_rect,mask_loc_opts
        defer { mask_loc_rect=old_rect; mask_loc_opts=old_opts }
        mask_loc_rect=rl.GetShaderLocation(shader,"clipMaskRect")
        mask_loc_opts=rl.GetShaderLocation(shader,"clipMaskOpts")
        preview_fx_test_vec2(t,shader,"uv0",{0,0})
        preview_fx_test_vec2(t,shader,"uv1",{1,1})
        preview_fx_test_vec2(t,shader,"center",{0.5,0.5})
        for name in ([]cstring{"contrast","satur","aspect"}) do preview_fx_test_float(t,shader,name,1)
        preview_fx_test_float(t,shader,"radius",0.5)
        image := rl.GenImageColor(100,100,rl.WHITE)
        defer rl.UnloadImage(image)
        tex := rl.LoadTextureFromImage(image)
        defer rl.UnloadTexture(tex)
        target := rl.LoadRenderTexture(100,100)
        defer rl.UnloadRenderTexture(target)
        for kind in 0 ..= 2 do for inverted in ([]bool{false,true}) do for soft in ([]f32{0,0.5}) {
            mask_upload(shader,{kind=kind,w=0.5,h=0.5,feather=soft,invert=inverted})
            rl.BeginTextureMode(target)
            rl.ClearBackground(rl.BLACK)
            rl.BeginShaderMode(shader)
            rl.DrawTexture(tex,0,0,rl.WHITE)
            rl.EndShaderMode()
            rl.EndTextureMode()
            result := rl.LoadImageFromTexture(target.texture)
            center := rl.GetImageColor(result,50,50).r
            outside := rl.GetImageColor(result,5,5).r
            testing.expectf(t,kind==0 ? center==255 && outside==255 : (inverted ? center==0 && outside==255 : center==255 && outside==0),"GPU mask kind=%d invert=%v soft=%f",kind,inverted,soft)
            if kind>0 && soft>0 {
                edge := rl.GetImageColor(result,69,50).r
                testing.expect(t,edge>0 && edge<255,"GPU soft edge has intermediate coverage")
            }
            rl.UnloadImage(result)
        }
    }
}

@(test)
mask_export_alone :: proc(t: ^testing.T) {
    t_export_reset(); defer history_clear()
    i := add_seg(0,0,0,4,0)
    for kind in 1 ..= 2 {
        segs[i].mask = {kind=kind,w=0.5,h=0.5}
        _, graph := t_build(t)
        testing.expectf(t, strings.contains(graph,"trim=end_frame=1,geq=lum="), "standalone mask kind=%d missing from export", kind)
    }
}

@(test)
mask_export_graph :: proc(t: ^testing.T) {
    t_export_reset(); defer history_clear()
    i := add_seg(0,0,0,4,0)
    segs[i].mask={kind=1,w=0.5,h=0.5}
    segs[i].rot=30
    _,graph := t_build(t)
    testing.expect(t,!strings.contains(graph,"geq=r="),"avoid per-frame RGB expressions")
    testing.expect(t,strings.contains(graph,"blend=all_mode=multiply:repeatlast=1"),"mask preserves source alpha")
    testing.expect(t,strings.index(graph,"geq=") < strings.index(graph,"rotate="),"mask rotates with clip")
}

@(test)
mask_ffmpeg_alpha_pixels :: proc(t: ^testing.T) {
    // Actual ffmpeg output: shape, inversion, softness, offset, and existing alpha.
    for kind in 1 ..= 2 do for soft in ([]f32{0,0.5}) do for inverted in ([]bool{false,true}) {
        b := strings.builder_make(context.temp_allocator)
        export_emit_clip_mask(&b,{kind=kind,x=0.1,w=0.5,h=0.5,feather=soft,invert=inverted},0)
        clause := strings.to_string(b)
        vf := fmt.tprintf("format=rgba,colorchannelmixer=aa=0.5,fade=out:s=0:n=4:alpha=1,setpts=PTS+2/TB%s,alphaextract",clause)
        data,state,err := exec_capture([]string{"ffmpeg","-v","error","-f","lavfi","-i","color=white:s=100x100:r=30:d=0.13","-vf",vf,"-fps_mode","passthrough","-pix_fmt","gray","-f","rawvideo","pipe:1"})
        if !testing.expectf(t,err==nil && state.exit_code==0 && len(data)==40000,"render mask kind=%d soft=%f invert=%v: %s",kind,soft,inverted,string(data[:min(200,len(data))])) do continue
        last := data[30000:]
        visible, hidden := 50*100+60, 5*100+5
        if inverted { visible, hidden = hidden, visible }
        testing.expect(t,abs(int(last[visible])-32)<=1 && last[hidden]==0,"mask persists while source alpha changes")
        center := data[50*100+60]
        outside := data[5*100+5]
        testing.expectf(t,inverted ? center==0 && abs(int(outside)-128)<=1 : abs(int(center)-128)<=1 && outside==0,"center/outside alpha kind=%d soft=%f invert=%v",kind,soft,inverted)
        if soft>0 {
            edge := data[50*100+80]
            testing.expect(t,edge>0 && edge<127,"feather produces intermediate alpha")
        }
        corner := data[70*100+80]
        if soft==0 && !inverted do testing.expect(t,kind==1 ? corner>120 : corner==0,"rectangle and ellipse have different corners")
    }
}
