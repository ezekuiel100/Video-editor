package main

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import win "core:sys/windows"

// Usa o comando completo, inclusive a saída de prévia. As verificações leem
// exclusivamente o MP4 reaberto, nunca os pixels da prévia em stdout.
@(test)
export_mp4_edicoes :: proc(t: ^testing.T) {
    dir := fmt.tprintf("_export_test_%d_%d", win.GetCurrentProcessId(), time.tick_now()._nsec)
    if !testing.expect(t, os.make_directory(dir) == nil, "criar pasta de teste") { return }
    defer os.remove(dir)
    src := fmt.tprintf("%s/fonte.mp4", dir)
    dst := fmt.tprintf("%s/editado.mp4", dir)
    defer os.remove(src)
    defer os.remove(dst)

    log, state, err := exec_capture([]string{
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i",
        "color=red:s=160x90:r=30:d=1[r];color=white:s=160x90:r=30:d=1[w];[r][w]concat=n=2:v=1:a=0",
        "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=2",
        "-c:v", "libx264", "-c:a", "aac", src,
    }, merge=true)
    if !testing.expectf(t, err == nil && state.exit_code == 0, "gerar fonte: %v %s", err, string(log)) { return }

    t_export_reset()
    defer t_export_reset()
    old_base, old_files, old_range := AUDIO_BASE, export_tmp_files, export_range_on
    AUDIO_BASE = fmt.tprintf("%s/temp", dir)
    export_tmp_files = nil
    export_range_on = false
    defer {
        for f in export_tmp_files { os.remove(f); delete(f) }
        delete(export_tmp_files)
        AUDIO_BASE, export_tmp_files, export_range_on = old_base, old_files, old_range
    }
    proj_w, proj_h = 160, 90
    nclips = 1
    clips[0].path = src
    clips[0].vw, clips[0].vh = 160, 90
    clips[0].dur = 2
    first := add_seg(0, 0, 1, 1)
    segs[first].opacity = 0.5
    segs[first].vol = 0
    segs[first].scale = 0.5
    x := &segs[first].anim.curves[1]
    key_put(x, 0, -0.18)
    key_put(x, 1, 0.18)
    add_seg(0, 1, 0, 1)
    nfx = 1
    fxsegs[0] = FxSeg{kind=FX_INVERT, track=1, start=1.5, dur=0.5, amount=1}

    args, _, built := export_build_args(dst, false)
    if !testing.expect(t, built, "montar exportação MP4") { return }
    log, state, err = exec_capture(args[:], merge=true)
    if !testing.expectf(t, err == nil && state.exit_code == 0, "exportar: %v %s", err, string(log[:min(len(log),1024)])) { return }

    // Uma linha central por quadro. Margem para compressão e conversões YUV.
    rgb, vs, ve := exec_capture([]string{"ffmpeg","-v","error","-i",dst,"-map","0:v:0",
        "-vf","crop=160:2,scale=160:1","-fps_mode","passthrough","-pix_fmt","rgb24","-f","rawvideo","pipe:1"})
    if !testing.expectf(t, ve == nil && vs.exit_code == 0 && len(rgb) == 60*160*3, "esperados 60 quadros, obtidos %d bytes RGB", len(rgb)) { return }
    for frame in 0..<60 {
        if abs(frame-30) <= 1 || abs(frame-45) <= 1 do continue
        expected := [3]int{128,128,128}
        if frame >= 30 do expected = {255,0,0}
        if frame >= 45 do expected = {0,255,255}
        row := rgb[frame*480:][:480]
        pixel := row[80*3:][:3]
        // O retângulo cinza ocupa metade do canvas e cruza o centro.
        if frame < 29 {
            left, right := 160, -1
            for i in 0..<160 {
                if row[3*i] > 64 {
                    left = min(left, i)
                    right = i
                }
            }
            center := 80 + 160 * (-0.18 + 0.36 * f32(frame)/30)
            if !testing.expectf(t, abs(right-left+1-80) <= 3 && abs(f32(left+right)/2-center) <= 4,
                "quadro %d: limites %d..%d, esperados 80 px centrados em %.1f", frame, left, right, center) { return }
        }
        for channel in 0..<3 {
            if !testing.expectf(t, abs(int(pixel[channel])-expected[channel]) < 22,
                "quadro %d: RGB %v, esperado %v", frame, pixel, expected) { return }
        }
    }

    pcm, as_, ae := exec_capture([]string{"ffmpeg","-v","error","-i",dst,"-map","0:a:0",
        "-ac","1","-ar","8000","-f","u8","pipe:1"})
    if !testing.expectf(t, ae == nil && as_.exit_code == 0 && abs(len(pcm)-16000) < 400,
        "áudio de 2 s a 8 kHz: %d amostras", len(pcm)) { return }
    // Janelas de 100 ms. Ignora as bordas para tolerar o preenchimento AAC.
    for window in 1..<19 {
        if window == 9 || window == 10 do continue
        energy := 0
        for sample in pcm[window*800:][:800] do energy += abs(int(sample)-128)
        testing.expectf(t, window < 10 ? energy < 800 : energy > 4*800,
            "áudio em %d ms: amplitude média %f", window*100, f32(energy)/800)
    }
}

