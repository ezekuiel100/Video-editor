package main

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import win "core:sys/windows"
import rl "vendor:raylib"

// Opt-in, dispositivo REAL e ffmpeg no PATH; pode emitir cliques muito baixos.
// Executar SOMENTE este teste, sem UI, sem suite concorrente:
// odin test src -define:AUDIO_OVERLAP_TEST=true -define:ODIN_TEST_THREADS=1 \
//     -define:ODIN_TEST_NAMES=audio_overlap_integration -out:audio_overlap_integration.exe
// Sem o define nao abre dispositivo, nao inicia ffmpeg e nao cria arquivos.
when #config(AUDIO_OVERLAP_TEST, false) {
    #assert(#config(ODIN_TEST_THREADS, 0) == 1, "teste de audio exige ODIN_TEST_THREADS=1")

    // Somente atomicos cruzam a fronteira da thread de audio. O callback nao
    // aloca, nao usa contexto Odin, nao chama testing e nao altera o buffer.
    aoi_capture: bool
    aoi_callbacks: i64
    aoi_power: u64
    aoi_frames: u64
    AOI_POWER_SCALE :: f64(1_000_000_000_000)

    aoi_mixed :: proc "c" (buffer: rawptr, frames: u32) {
        intrinsics.atomic_add(&aoi_callbacks, 1)
        if intrinsics.atomic_load(&aoi_capture) {
            samples := ([^]f32)(buffer)
            power: f64
            for i in 0 ..< int(frames)*2 { // raylib mixed processor: float32 stereo
                x := f64(samples[i])
                power += x*x
            }
            intrinsics.atomic_add(&aoi_power, u64(power * AOI_POWER_SCALE))
            intrinsics.atomic_add(&aoi_frames, u64(frames))
        }
        intrinsics.atomic_add(&aoi_callbacks, -1)
    }

    aoi_capture_stop :: proc() {
        _ = intrinsics.atomic_exchange(&aoi_capture, false)
        // Nao basta dormir: um callback que viu true pode ainda estar somando.
        // Depois deste drain, callbacks futuros veem false antes de ler os dados.
        for intrinsics.atomic_load(&aoi_callbacks) != 0 do time.sleep(time.Millisecond)
    }

    aoi_ffmpeg :: proc(t: ^testing.T, args: []string) -> bool {
        p, _, _, err := spawn(args)
        if !testing.expectf(t, err == nil, "iniciar ffmpeg: %v", err) { return false }
        result, wait_err := os.process_wait(p, 5*time.Second)
        if !result.exited {
            _ = os.process_kill(p)
            _, _ = os.process_wait(p) // sempre reap, inclusive em timeout
        }
        return testing.expectf(t, wait_err == nil && result.exited && result.exit_code == 0,
                               "ffmpeg deve terminar em 5s: %v / %v", result, wait_err)
    }

    aoi_wave_rms :: proc(t: ^testing.T, path: string) -> f64 {
        w := rl.LoadWave(strings.clone_to_cstring(path, context.temp_allocator))
        if !testing.expect(t, w.data != nil, "abrir WAV de referencia ffmpeg") { return 0 }
        defer rl.UnloadWave(w)
        if !testing.expect(t, w.channels == 2 && w.sampleRate == 48000 && w.frameCount >= 48000,
                           "referencia stereo 48k com pelo menos 1s") { return 0 }
        samples := rl.LoadWaveSamples(w)
        if !testing.expect(t, samples != nil, "converter WAV real para float32") { return 0 }
        defer rl.UnloadWaveSamples(samples)
        power: f64
        // Mesmo plateau usado na captura (100..400ms), longe das bordas.
        for i in 4800*2 ..< 19200*2 { x := f64(samples[i]); power += x*x }
        return math.sqrt(power / f64((19200-4800)*2))
    }

    aoi_measure :: proc(t: ^testing.T, overlap: bool) -> f64 {
        aoi_capture_stop()
        st.playing = false
        rl.StopMusicStream(clips[0].music)
        for i in 0 ..< nsegs {
            for slot in 0 ..< 2 {
                if spv[i][slot].ok do rl.StopMusicStream(spv[i][slot].music)
                spv[i][slot].on = false
            }
        }
        segs[0].muted = !overlap // owner e stream nativo permanecem os mesmos
        st.playhead = 0
        st.playing = true
        set_play_clip(1, 0)
        started := time.tick_now()
        collecting := false
        for {
            elapsed := time.tick_diff(started, time.tick_now())
            if elapsed >= 400*time.Millisecond do break
            st.playhead = f32(time.duration_seconds(elapsed))
            g_frame_no += 1 // nao ficar preso na guarda hush do seek
            rl.SetMusicVolume(clips[0].music, seg_gain(1, st.playhead)*player_vol)
            rl.UpdateMusicStream(clips[0].music)
            audio_secondary()
            audio_speed_preview() // sincronizacao, ganho, render e streaming REAIS
            if !collecting && elapsed >= 100*time.Millisecond {
                intrinsics.atomic_store(&aoi_power, 0)
                intrinsics.atomic_store(&aoi_frames, 0)
                intrinsics.atomic_store(&aoi_capture, true)
                collecting = true
            }
            time.sleep(2*time.Millisecond)
        }
        aoi_capture_stop()
        count := intrinsics.atomic_load(&aoi_frames)
        power := intrinsics.atomic_load(&aoi_power)
        st.playing = false
        rl.StopMusicStream(clips[0].music)
        audio_secondary()
        audio_speed_preview()
        if !testing.expectf(t, count >= 4800, "capturar >=100ms reais, frames=%d", count) { return 0 }
        if overlap {
            testing.expect(t, spv[0][0].ok && !spv[0][0].on,
                           "SPV real permanece carregado e pausa no fim da medicao")
        }
        return math.sqrt(f64(power) / AOI_POWER_SCALE / f64(count*2))
    }

    @(test)
    audio_overlap_integration :: proc(t: ^testing.T) {
        if !testing.expect(t, !rl.IsAudioDeviceReady() && spv_thr == nil && spv_render_idx < 0 &&
                           len(spv_trash) == 0, "executar isolado, sem dispositivo/worker/lixeira existentes") { return }
        for i in 0 ..< MAX_SEGS {
            for slot in 0 ..< 2 {
                if !testing.expect(t, !spv[i][slot].ok && spv[i][slot].path == "",
                                   "nao substituir streams de outro teste") { return }
            }
        }
        t_reset()
        old_base := AUDIO_BASE
        old_serial := spv_serial
        old_frame := g_frame_no
        old_vol := player_vol
        old_closing := intrinsics.atomic_load(&app_closing)
        // Prefixo relativo ao workspace, exclusivo por PID + tick. Nenhum wildcard
        // de limpeza: apenas os arquivos de que este teste assume a posse.
        base := fmt.aprintf("./audio_overlap_%d_%d", u32(win.GetCurrentProcessId()), time.tick_now()._nsec)
        fixture := fmt.aprintf("%s_fixture.wav", base)
        exported := fmt.aprintf("%s_amix.wav", base)
        AUDIO_BASE = base
        device, attached: bool
        defer {
            aoi_capture_stop()
            if attached do rl.DetachAudioMixedProcessor(aoi_mixed)
            // Join ANTES de soltar argv, slots, paths e globals usados pelo worker.
            if spv_thr != nil {
                intrinsics.atomic_store(&app_closing, true)
                thread.join(spv_thr)
                spv_poll() // destroy, argv e arquivo em voo continuam sob posse da producao
            }
            for i in 0 ..< nsegs do spv_release(i)
            if clips[0].has_audio { rl.UnloadMusicStream(clips[0].music); clips[0].has_audio = false }
            if device do rl.CloseAudioDevice()
            // CloseAudioDevice fecha quaisquer handles de streaming restantes.
            for _ in 0 ..< 100 {
                spv_trash_sweep()
                if len(spv_trash) == 0 do break
                time.sleep(10*time.Millisecond)
            }
            testing.expect(t, len(spv_trash) == 0, "remover todos os WAVs SPV proprios")
            // Se houve falha de remocao, reportar sem apagar arquivos alheios.
            for p in spv_trash do delete(p)
            delete(spv_trash); spv_trash = nil
            if os.exists(fixture) do testing.expect(t, os.remove(fixture) == nil, "remover fixture propria")
            if os.exists(exported) do testing.expect(t, os.remove(exported) == nil, "remover referencia propria")
            delete(clips[0].path); clips[0].path = ""
            delete(fixture); delete(exported)
            AUDIO_BASE = old_base
            delete(base)
            spv = {}; spv_serial = old_serial
            spv_render_idx = -1; spv_render_slot = 0; spv_render_ci = 0; spv_render_key = 0
            intrinsics.atomic_store(&spv_done, false); intrinsics.atomic_store(&spv_ok, false)
            intrinsics.atomic_store(&aoi_power, 0); intrinsics.atomic_store(&aoi_frames, 0)
            intrinsics.atomic_store(&app_closing, old_closing)
            t_reset()
            nclips = 0
            player_vol = old_vol; g_frame_no = old_frame
            seek_pending = false; seek_pending_loc = 0; smooth_bad = 0
        }
        // DC baixo em vez de seno: dois decoders iniciados sequencialmente teriam
        // fases distintas a 440Hz e poderiam CANCELAR apesar da soma correta.
        // O plateau constante torna RMS aditivo e independente dessa latencia.
        // Nao mutar SetMasterVolume: a posicao do callback em relacao a ele varia.
        if !aoi_ffmpeg(t, []string{"ffmpeg", "-nostdin", "-y", "-hide_banner", "-loglevel", "error",
                       "-f", "lavfi", "-i", "aevalsrc=0.05|0.05:s=48000:d=2",
                       "-c:a", "pcm_s16le", fixture}) { return }
        if !aoi_ffmpeg(t, []string{"ffmpeg", "-nostdin", "-y", "-hide_banner", "-loglevel", "error",
                       "-i", fixture, "-i", fixture, "-filter_complex",
                       "[0:a][1:a]amix=inputs=2:normalize=0[a]", "-map", "[a]",
                       "-c:a", "pcm_s16le", exported}) { return }
        rl.InitAudioDevice()
        device = rl.IsAudioDeviceReady()
        if !testing.expect(t, device, "dispositivo de audio real obrigatorio; nao simular/ignorar") { return }
        single_reference := aoi_wave_rms(t, fixture)
        mix_reference := aoi_wave_rms(t, exported)
        if !testing.expect(t, single_reference > 0.04 && mix_reference > 0.08,
                           "ffmpeg produziu sinal DC nao silencioso") { return }
        nclips = 1; nsegs = 2
        clips[0].path = strings.clone(fixture)
        clips[0].probed = true; clips[0].src_audio = true
        clips[0].dur = 2; clips[0].aid = 1
        if !testing.expect(t, music_open(&clips[0], fixture), "abrir stream NATIVO real") { return }
        clips[0].music_full = true // nenhuma extracao de chunks fora da fixture curta
        for i in 0 ..< nsegs {
            segs[i] = Seg{src = 0, start = 0, in_off = 0, dur = 2, track = i, vol = 1, speed = 1}
        }
        play_clip = -1; st.playhead = 0; st.playing = false
        player_vol = 1
        intrinsics.atomic_store(&app_closing, false)
        spv_prepare_preview() // scheduler precisa preparar DUPLICADO mesmo PAUSADO
        if !testing.expect(t, spv_render_idx == 0, "scheduler pediu copia inferior antes de Play") { return }
        started := time.tick_now()
        for spv_render_idx >= 0 && time.tick_diff(started, time.tick_now()) < 5*time.Second {
            spv_poll()
            time.sleep(5*time.Millisecond)
        }
        if !testing.expect(t, spv_render_idx < 0 && spv[0][0].ok && !spv[0][0].on &&
                           spv[0][0].key == spv_key(0, 0), "WAV SPV real pronto pausado em <=5s") { return }
        testing.expect(t, clips[0].music.ctxData != spv[0][0].music.ctxData,
                       "copia carregada em decoder independente do stream nativo")
        rl.AttachAudioMixedProcessor(aoi_mixed)
        attached = true
        single := aoi_measure(t, false)
        both := aoi_measure(t, true)
        if !testing.expectf(t, single > 0.03, "captura nativa nao silenciosa: RMS=%f", single) { return }
        ratio := both/single
        reference_ratio := mix_reference/single_reference
        // O mixer/device pode aplicar pan law e ganho global (WASAPI/raylib).
        // Calibrar com o nativo evita presumir que float do callback == WAV.
        // A mesma calibracao deve prever o amix real, sem normalize=1.
        device_gain := single/single_reference
        testing.expectf(t, abs(both/(mix_reference*device_gain) - 1) <= 0.20,
                        "preview vs amix calibrado: preview=%f export=%f device_gain=%f",
                        both, mix_reference, device_gain)
        testing.expectf(t, abs(ratio/reference_ratio - 1) <= 0.20 && ratio >= 1.6 && ratio <= 2.4,
                        "copias identicas SOMAM: single=%f both=%f ratio=%f ffmpeg=%f",
                        single, both, ratio, reference_ratio)
        fmt.printfln("audio overlap real: single=%f both=%f ratio=%f amix=%f", single, both, ratio, reference_ratio)
    }
}
