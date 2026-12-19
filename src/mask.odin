package main

import rl "vendor:raylib"
import "core:fmt"
import "core:strings"

// Coordinates refer to the displayed crop, before clip rotation/placement.
// Zero kind disables the mask, including in projects saved before masks existed.
ClipMask :: struct {
    kind: int, // 0 off, 1 rectangle, 2 ellipse
    x, y: f32, // offset from center
    w, h: f32, // full size; zero defaults to 60%
    feather: f32, // inward softness as a fraction of the shape radius
    invert: bool,
}

mask_norm :: proc(m: ClipMask) -> ClipMask {
    r := m
    r.kind = clamp(r.kind, 0, 2)
    r.x = clamp(r.x, -0.5, 0.5); r.y = clamp(r.y, -0.5, 0.5)
    r.w = r.w <= 0 ? 0.6 : clamp(r.w, 0.02, 2)
    r.h = r.h <= 0 ? 0.6 : clamp(r.h, 0.02, 2)
    r.feather = clamp(r.feather, 0, 1)
    return r
}

mask_upload :: proc(shader: rl.Shader, mask: ClipMask) {
    m := mask_norm(mask)
    rect := [4]f32{0.5+m.x, 0.5+m.y, m.w, m.h}
    opts := [4]f32{f32(m.kind), m.feather, m.invert ? 1 : 0, 0}
    rl.SetShaderValue(shader, mask_loc_rect, &rect, .VEC4)
    rl.SetShaderValue(shader, mask_loc_opts, &opts, .VEC4)
}

// Keep source alpha (transparent PNG/chroma) and multiply by the mask.
// st() avoids expanding the smoothstep polynomial into a huge expression.
export_emit_clip_mask :: proc(b: ^strings.Builder, mask: ClipMask, tag: int) {
    m := mask_norm(mask)
    if m.kind == 0 do return
    qx := fmt.tprintf("abs((X/W-%.6f)*2/%.6f)", 0.5+m.x, m.w)
    qy := fmt.tprintf("abs((Y/H-%.6f)*2/%.6f)", 0.5+m.y, m.h)
    d := m.kind == 1 ? fmt.tprintf("max(%s,%s)", qx, qy) : fmt.tprintf("sqrt(pow(%s,2)+pow(%s,2))", qx, qy)
    a := fmt.tprintf("lte(%s,1)", d)
    if m.feather > 0.0001 {
        a = fmt.tprintf("(st(0,clip((%s-%.6f)/%.6f,0,1));1-ld(0)*ld(0)*(3-2*ld(0)))", d, 1-m.feather, m.feather)
    }
    if m.invert do a = fmt.tprintf("(1-(%s))", a)
    // Use the first frame's dimensions and timestamp for the static shape.
    // Keep the source alpha live (cutout, chroma key, transparent media).
    fmt.sbprintf(b, ",format=rgba,split[cmrgb%d][cmin%d];[cmin%d]alphaextract,split[cma%d][cmshape%d];", tag, tag, tag, tag, tag)
    fmt.sbprintf(b, "[cmshape%d]trim=end_frame=1,geq=lum='255*(%s)'[cmm%d];", tag, a, tag)
    fmt.sbprintf(b, "[cma%d][cmm%d]blend=all_mode=multiply:repeatlast=1[cmout%d];[cmrgb%d][cmout%d]alphamerge,format=rgba", tag, tag, tag, tag, tag)
}

inspector_mask :: proc(sg: ^Seg, x, y0, w: f32) -> f32 {
    y := y0
    if inspector_group("Máscara", .Mask, x, y, w, &insp_mask_open, sg.mask.kind != 0) {
        sg.mask = {}
        inspector_clear_focus()
    }
    y += INSP_HDR_H + 4
    if !insp_mask_open do return y
    labels := [3]cstring{"Nenhuma", "Retângulo", "Elipse"}
    if k := ui_segmented({x,y,w,30}, labels[:], sg.mask.kind); k >= 0 {
        sg.mask.kind = k
        inspector_clear_focus()
    }
    y += 40
    if sg.mask.kind == 0 do return y
    m := mask_norm(sg.mask)
    inspector_row(60, "Centro X", x,y,w,&m.x,-0.5,0.5,100,1,"%")
    y += ROW_STEP
    inspector_row(61, "Centro Y", x,y,w,&m.y,-0.5,0.5,100,1,"%")
    y += ROW_STEP
    inspector_row(62, "Largura", x,y,w,&m.w,0.02,2,100,1,"%", 0.6)
    y += ROW_STEP
    inspector_row(63, "Altura", x,y,w,&m.h,0.02,2,100,1,"%", 0.6)
    y += ROW_STEP
    inspector_row(64, "Suavidade", x,y,w,&m.feather,0,1,100,0,"%")
    y += ROW_STEP
    if ui_btn({x,y,w,28}, m.invert ? "Inverter: ligado" : "Inverter: desligado", m.invert) do m.invert = !m.invert
    sg.mask = m
    return y + 42
}
