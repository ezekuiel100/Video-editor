package main

import "core:fmt"
import "core:strings"
import "core:testing"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"

@(test)
preview_fx_stack_capacity_and_order :: proc(t: ^testing.T) {
    testing.expect(t, MAX_FX == 32 && FX_STACK == MAX_FX, "a pilha deve comportar os 32 efeitos da timeline")
    stk: Fx_Stack
    testing.expect(t, stk.n == 0, "pilha vazia")
    for i in 0 ..< MAX_FX {
        v := f32(i)
        ok := fx_stack_push(&stk, i + 2, (v + 1)/64, v + 0.25, -v - 0.5,
                            {v/64, (v + 1)/128}, (v + 2)/64)
        testing.expectf(t, ok && stk.n == i + 1, "push do slot %d deve incrementar n", i)
    }
    // Releia TODOS os slots depois de completar a pilha: detecta truncamento,
    // sobrescrita e troca de ordem, inclusive após os antigos quatro slots.
    for i in 0 ..< MAX_FX {
        v := f32(i)
        testing.expectf(t, stk.kind[i] == f32(i + 2), "kind no slot %d", i)
        testing.expectf(t, stk.amt[i] == (v + 1)/64, "amount no slot %d", i)
        testing.expectf(t, stk.time[i] == v + 0.25, "time no slot %d", i)
        testing.expectf(t, stk.ang[i] == -v - 0.5, "angle no slot %d", i)
        testing.expectf(t, stk.ctr[i] == [2]f32{v/64, (v + 1)/128}, "centro XY no slot %d", i)
        testing.expectf(t, stk.rad[i] == (v + 2)/64, "radius no slot %d", i)
    }
    before := stk
    for _ in 0 ..< 2 {
        testing.expect(t, !fx_stack_push(&stk, 99, -1, -2, -3, {-4, -5}, -6), "overflow deve ser rejeitado")
        testing.expect(t, stk == before, "overflow nao pode alterar n nem qualquer parametro")
    }
}

@(test)
preview_fx_shader_capacity_source :: proc(t: ^testing.T) {
    source := string(bulge_shader_source())
    testing.expect(t, strings.has_prefix(source, "#version 330\n"), "#version deve ser a primeira linha, sem prefixo/BOM")
    generated := fmt.tprintf("\n#define NFX %d\n", MAX_FX)
    testing.expect(t, strings.contains(source, generated), "NFX deve ser gerado a partir de MAX_FX")
    testing.expect(t, strings.contains(source, "\n#define NFX 32\n"), "regressao: shader deve aceitar 32 efeitos")
    testing.expect(t, !strings.contains(source, "FX_STACK_CAPACITY"), "placeholder nao pode chegar ao compilador GLSL")
}

// Opt-in: requer OpenGL 3.3 e uma sessao com display, mesmo com janela oculta.
// Executar isoladamente e com -define:ODIN_TEST_THREADS=1: raylib/GL e as
// localizacoes globais nao sao thread-safe. Sem este define, testes CPU nao abrem GL.
// odin test src -define:PREVIEW_GPU_TEST=true -define:ODIN_TEST_THREADS=1 \
//     -define:ODIN_TEST_NAMES=preview_fx_stack_gpu
when #config(PREVIEW_GPU_TEST, false) {
    preview_fx_test_float :: proc(t: ^testing.T, shader: rl.Shader, name: cstring, value: f32) -> bool {
        loc := rl.GetShaderLocation(shader, name)
        if !testing.expectf(t, loc >= 0, "uniform obrigatorio: %s", name) do return false
        v := value
        rl.SetShaderValue(shader, loc, &v, .FLOAT)
        return true
    }

    preview_fx_test_vec2 :: proc(t: ^testing.T, shader: rl.Shader, name: cstring, value: [2]f32) -> bool {
        loc := rl.GetShaderLocation(shader, name)
        if !testing.expectf(t, loc >= 0, "uniform obrigatorio: %s", name) do return false
        v := value
        rl.SetShaderValue(shader, loc, &v, .VEC2)
        return true
    }

    // Referencia CPU da inversao parcial: apenas um framebuffer no final;
    // nao quantizar a cada efeito, pois a producao aplica a pilha numa passada.
    preview_fx_test_reference :: proc(stk: ^Fx_Stack) -> [3]f32 {
        c := [3]f32{32.0/255, 64.0/255, 96.0/255}
        for i in 0 ..< stk.n {
            if stk.kind[i] != 10 do continue
            a := clamp(stk.amt[i], 0, 1)
            for j in 0 ..< 3 do c[j] = c[j]*(1 - a) + (1 - c[j])*a
        }
        return c * 255
    }

    preview_fx_test_render :: proc(t: ^testing.T, shader: rl.Shader, tex: rl.Texture2D,
                                  target: rl.RenderTexture2D, stk: ^Fx_Stack, label: string, inverted: bool) {
        // O upload e o GLSL sao os de PRODUCAO, nao replicas do caminho testado.
        fx_stack_upload(shader, stk)
        rl.BeginTextureMode(target)
        rl.ClearBackground(rl.BLANK)
        rl.BeginShaderMode(shader)
        rl.DrawTexturePro(tex, {0, 0, 8, 8}, {0, 0, 8, 8}, {}, 0, rl.WHITE)
        rl.EndShaderMode()
        rl.EndTextureMode() // descarrega o batch antes do readback/proximo upload
        image := rl.LoadImageFromTexture(target.texture)
        if !testing.expectf(t, image.data != nil, "readback: %s", label) do return
        defer rl.UnloadImage(image)
        if !testing.expect(t, image.width == 8 && image.height == 8, "readback 8x8") do return
        expected := preview_fx_test_reference(stk)
        for y: i32 = 0; y < 8; y += 1 {
            for x: i32 = 0; x < 8; x += 1 {
                p := rl.GetImageColor(image, x, y)
                actual := [3]f32{f32(p.r), f32(p.g), f32(p.b)}
                for channel in 0 ..< 3 {
                    testing.expectf(t, abs(actual[channel] - expected[channel]) <= 3,
                                    "%s pixel (%d,%d), canal %d: GPU=%v CPU=%v", label, x, y, channel, actual[channel], expected[channel])
                }
                testing.expectf(t, p.a == 255, "%s pixel (%d,%d): alpha deve permanecer opaco, recebido %d", label, x, y, p.a)
                if inverted {
                    // Evita falso positivo com shader default/passthrough.
                    testing.expectf(t, p.r > 210 && p.g > 180 && p.b > 150 && p.r > p.b,
                                    "%s pixel (%d,%d) deve estar realmente invertido", label, x, y)
                }
            }
        }
    }

    @(test)
    preview_fx_stack_gpu :: proc(t: ^testing.T) {
        if !testing.expect(t, !rl.IsWindowReady(), "teste GPU requer processo sem janela existente") do return
        rl.SetConfigFlags({.WINDOW_HIDDEN})
        rl.InitWindow(16, 16, "preview FX stack test")
        defer {
            rl.CloseWindow()
            rl.SetConfigFlags({})
        }
        if !testing.expect(t, rl.IsWindowReady(), "criar contexto GL com janela oculta") do return
        shader := rl.LoadShaderFromMemory(nil, bulge_shader_source())
        if !testing.expect(t, shader.id != 0 && shader.id != rlgl.GetShaderIdDefault(),
                           "GLSL de producao deve compilar/linkar, sem fallback ao shader default") { return }
        defer rl.UnloadShader(shader)

        saved := [7]i32{fx_loc_n, fx_loc_kind, fx_loc_amt, fx_loc_time, fx_loc_ang, fx_loc_ctr, fx_loc_rad}
        defer {
            fx_loc_n = saved[0]; fx_loc_kind = saved[1]; fx_loc_amt = saved[2]
            fx_loc_time = saved[3]; fx_loc_ang = saved[4]; fx_loc_ctr = saved[5]; fx_loc_rad = saved[6]
        }
        fx_loc_n = rl.GetShaderLocation(shader, "fxN")
        fx_loc_kind = rl.GetShaderLocation(shader, "fxKind[0]")
        fx_loc_amt = rl.GetShaderLocation(shader, "fxAmt[0]")
        fx_loc_time = rl.GetShaderLocation(shader, "fxTime[0]")
        fx_loc_ang = rl.GetShaderLocation(shader, "fxAng[0]")
        fx_loc_ctr = rl.GetShaderLocation(shader, "fxCtr[0]")
        fx_loc_rad = rl.GetShaderLocation(shader, "fxRad[0]")
        for loc in ([7]i32{fx_loc_n, fx_loc_kind, fx_loc_amt, fx_loc_time, fx_loc_ang, fx_loc_ctr, fx_loc_rad}) {
            if !testing.expect(t, loc >= 0, "todos os uniforms da pilha devem estar ativos") do return
        }
        if !preview_fx_test_vec2(t, shader, "uv0", {0, 0}) do return
        if !preview_fx_test_vec2(t, shader, "uv1", {1, 1}) do return
        if !preview_fx_test_vec2(t, shader, "center", {0.5, 0.5}) do return
        for name in ([]cstring{"rgb", "tBlur", "tPix"}) {
            if !preview_fx_test_vec2(t, shader, name, {0, 0}) do return
        }
        for name in ([]cstring{"contrast", "satur", "aspect"}) {
            if !preview_fx_test_float(t, shader, name, 1) do return
        }
        if !preview_fx_test_float(t, shader, "radius", 0.5) do return
        for name in ([]cstring{"strength", "bright", "look", "vignette", "temp", "wipeEdge", "wipeFeather", "wipeInv", "wipeKind", "tNeg"}) {
            if !preview_fx_test_float(t, shader, name, 0) do return
        }

        image := rl.GenImageColor(8, 8, {32, 64, 96, 255})
        if !testing.expect(t, image.data != nil, "imagem solida") do return
        defer rl.UnloadImage(image)
        tex := rl.LoadTextureFromImage(image)
        if !testing.expect(t, rl.IsTextureValid(tex), "textura solida") do return
        defer rl.UnloadTexture(tex)
        target := rl.LoadRenderTexture(8, 8)
        if !testing.expect(t, rl.IsRenderTextureValid(target), "render target 8x8") do return
        defer rl.UnloadRenderTexture(target)

        // Dados nao neutros fora de n=0 detectam um fxN ausente/incorreto.
        empty: Fx_Stack
        for i in 0 ..< FX_STACK { empty.kind[i] = 10; empty.amt[i] = 0.1 }
        preview_fx_test_render(t, shader, tex, target, &empty, "n=0", false)
        for slot in ([]int{4, 31}) {
            stk: Fx_Stack
            for i in 0 ..= slot {
                if !testing.expect(t, fx_stack_push(&stk, 10, i == slot ? f32(1) : f32(0),
                                                  f32(i), 0, {0.5, 0.5}, 0.5), "empilhar ate o slot alvo") { return }
            }
            preview_fx_test_render(t, shader, tex, target, &stk, fmt.tprintf("invert slot %d", slot), true)
        }
        all: Fx_Stack
        for i in 0 ..< MAX_FX {
            if !testing.expect(t, fx_stack_push(&all, 10, 0.1, f32(i), 0, {0.5, 0.5}, 0.5), "32 inversoes parciais") do return
        }
        preview_fx_test_render(t, shader, tex, target, &all, "32 inversoes de 0.1", false)
        // Reutiliza o shader apos 32 efeitos para provar que fxN tambem e zerado.
        preview_fx_test_render(t, shader, tex, target, &empty, "n=0 apos pilha cheia", false)
    }
}
