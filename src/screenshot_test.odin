package main

import "core:testing"
import "core:fmt"
import "core:os"
import rl "vendor:raylib"

// Decode sem janela/GL: a captura deve preservar os pixels da fonte,
// mesmo com o player configurado para uma textura de 360p.
@(test)
screenshot_resolucao_original :: proc(t: ^testing.T) {
    for dims in ([][2]i32{{1920,1080}, {1080,1920}}) {
        path := fmt.tprintf("shot_test_%d_%d.mkv", dims[0], dims[1])
        _, state, err := exec_capture([]string{
            "ffmpeg", "-y", "-nostdin", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", fmt.tprintf("color=c=red:s=%dx%d:r=2:d=1", dims[0], dims[1]),
            "-c:v", "ffv1", path,
        })
        testing.expect(t, err == nil && state.exit_code == 0, "gerar fonte de teste")
        if err != nil || state.exit_code != 0 do return
        c := Clip{path = path, vw = dims[0], vh = dims[1], dur = 1, v_dur = 1, cfps = 2, dw = 640, dh = 360}
        for ts in ([]f32{0, 0.5, 1}) {
            img := screenshot_load_frame(&c, ts)
            testing.expect(t, img.data != nil, "decode inclusive no fim do clipe")
            if img.data != nil {
                testing.expect(t, img.width == dims[0] && img.height == dims[1], "sem limite de resolucao da previa nem barras")
                pixel := rl.GetImageColor(img, img.width/2, img.height/2)
                testing.expect(t, pixel.r > 240 && pixel.g < 15 && pixel.b < 15, "pixels da fonte preservados")
                rl.UnloadImage(img)
            }
        }
        os.remove(path)
    }
}
