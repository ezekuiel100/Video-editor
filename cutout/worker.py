"""SAM 2 video segmentation. Protocol: one integer progress per stdout line.

The committed artifact is an immutable, headerless gray8 mask sequence. All
timing is in source seconds, so splitting/trimming/retiming needs no new AI run.
"""
import argparse
from contextlib import nullcontext
import math
import os
from pathlib import Path
import subprocess
import sys
import time


MODEL_IDS = {
    "fast": "facebook/sam2.1-hiera-tiny",
    "detailed": "facebook/sam2.1-hiera-base-plus",
}


def bundled_model(quality):
    models = Path(__file__).resolve().parent / "models"
    embedded_runtime = (Path(sys.executable).resolve().parent / "python312._pth").is_file()
    if not models.exists() and not embedded_runtime:
        return None  # Source checkout: retain the development cache/download path.
    model = models / quality
    if not all((model / name).is_file() for name in
               ("config.json", "preprocessor_config.json", "model.safetensors")):
        raise RuntimeError("Modelo IA do programa ausente/incompleto. Reinstale o editor.")
    return model


def analysis_size(width, height):
    # Preserve detail BEFORE SAM2's own 1024px resize, independently of the
    # stored mask resolution. Reducing a portrait to 256x512 first loses hair
    # and clothing detail which an upscale inside the processor cannot restore.
    scale = 1024 / max(width, height)
    return max(2, round(width * scale / 2) * 2), max(2, round(height * scale / 2) * 2)


def mask_image(logits, width, height):
    """Antialias a zero-level contour, without globally blurring thin parts.

    Threshold at twice the saved mask resolution, then area-downsample. This
    retains opaque interiors/transparent exteriors and subpixel edge coverage;
    a sigmoid of logits would incorrectly turn uncertainty into transparency.
    """
    import torch
    from PIL import Image

    contour = torch.nn.functional.interpolate(
        logits.float(), size=(height * 2, width * 2), mode="bilinear", align_corners=False)
    coverage = torch.nn.functional.avg_pool2d((contour > 0).float(), 2)
    pixels = (coverage[0, 0] * 255).round().to(torch.uint8).cpu().numpy()
    return Image.fromarray(pixels)


def read_frame(pipe, size):
    data = bytearray()
    while len(data) < size:
        chunk = pipe.read(size - len(data))
        if not chunk:
            if data:
                raise RuntimeError("Quadro de video incompleto")
            return None
        data.extend(chunk)
    return bytes(data)


def release_stream_history(session, frame_idx, keep):
    """Forward-only streaming, using the pinned Transformers 4.57.3 session.

    Keep the frame keys: SAM2 uses their count for timestamps/pointer attention.
    The original prompt and all temporal memories the next step needs survive.
    Raw images already encoded are never read again in this worker.
    """
    session.processed_frames[frame_idx] = None
    expired = frame_idx - keep
    if expired >= 0:
        for outputs in session.output_dict_per_obj.values():
            outputs["non_cond_frame_outputs"].pop(expired, None)


def main():
    started = time.perf_counter()
    p = argparse.ArgumentParser()
    for key in ("input", "output", "ffmpeg"):
        p.add_argument("--" + key, required=True)
    for key in ("width", "height"):
        p.add_argument("--" + key, required=True, type=int)
    for key in ("begin", "duration"):
        p.add_argument("--" + key, required=True, type=float)
    p.add_argument("--points", required=True, help="normalized x,y,label;...")
    p.add_argument("--quality", choices=MODEL_IDS, default="fast")
    a = p.parse_args()
    local_model = bundled_model(a.quality)
    if local_model is not None:
        os.environ["HF_HUB_OFFLINE"] = "1"
        os.environ["TRANSFORMERS_OFFLINE"] = "1"
    import numpy as np
    import torch
    from PIL import Image
    from transformers import Sam2VideoModel, Sam2VideoProcessor

    torch.set_num_threads(max(1, min(4, os.cpu_count() or 1)))
    device = "cuda" if torch.cuda.is_available() else "cpu"
    mixed_precision = device == "cuda" and torch.cuda.is_bf16_supported()
    if device == "cuda":
        # Use Tensor Cores for operations which remain in float32, too.
        torch.set_float32_matmul_precision("high")
    precision = torch.autocast("cuda", dtype=torch.bfloat16) if mixed_precision else nullcontext()
    model_id = MODEL_IDS[a.quality]
    print("0", flush=True)
    if local_model is not None:
        processor = Sam2VideoProcessor.from_pretrained(local_model, local_files_only=True)
        model = Sam2VideoModel.from_pretrained(local_model, local_files_only=True, attn_implementation="sdpa")
    else:
        try:
            processor = Sam2VideoProcessor.from_pretrained(model_id, local_files_only=True)
            model = Sam2VideoModel.from_pretrained(model_id, local_files_only=True, attn_implementation="sdpa")
        except OSError:
            processor = Sam2VideoProcessor.from_pretrained(model_id)
            model = Sam2VideoModel.from_pretrained(model_id, attn_implementation="sdpa")
    model = model.to(device).eval()
    session = processor.init_video_session(inference_device=device, dtype=torch.float32)
    history_size = max(model.config.num_maskmem, model.config.max_object_pointers_in_encoder)
    frame_width, frame_height = analysis_size(a.width, a.height)
    points = [tuple(map(float, v.split(","))) for v in a.points.split(";")]
    coords = [[[[x * frame_width, y * frame_height] for x, y, _ in points]]]
    labels = [[[int(label) for _, _, label in points]]]
    cmd = [a.ffmpeg, "-v", "error", "-ss", str(a.begin), "-i", a.input,
           "-t", str(a.duration), "-an", "-vf",
           f"fps=15,scale={frame_width}:{frame_height}:flags=lanczos", "-pix_fmt", "rgb24",
           "-f", "rawvideo", "pipe:1"]
    output = Path(a.output)
    partial = output.with_suffix(".partial")
    expected = max(1, math.ceil(a.duration * 15))
    count = 0
    ready = time.perf_counter()
    print(f"Motor: {device}; precisao: {'bf16 mista' if mixed_precision else 'float32'}; "
          f"preparacao: {ready - started:.2f}s", file=sys.stderr, flush=True)
    print(f"Modelo: {model_id}; entrada: {frame_width}x{frame_height}; "
          f"mascara: {a.width}x{a.height}", file=sys.stderr, flush=True)
    try:
        with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=sys.stderr) as video:
            try:
                with partial.open("wb") as masks, torch.inference_mode(), precision:
                    while True:
                        raw = read_frame(video.stdout, frame_width * frame_height * 3)
                        if raw is None:
                            break
                        frame = Image.frombytes("RGB", (frame_width, frame_height), raw)
                        # Sam2ImageProcessorFast resizes/normalizes on the GPU.
                        # Transferring only after preprocessing left this on CPU.
                        inputs = processor(images=frame, device=device, return_tensors="pt")
                        if count == 0:
                            processor.add_inputs_to_inference_session(
                                inference_session=session, frame_idx=0, obj_ids=1,
                                input_points=coords, input_labels=labels,
                                original_size=inputs.original_sizes[0])
                        result = model(inference_session=session, frame=inputs.pixel_values[0])
                        mask = mask_image(result.pred_masks, a.width, a.height)
                        if count == 0 and not np.any(mask):
                            raise RuntimeError("Alvo vazio. Escolha outro ponto no objeto.")
                        masks.write(mask.tobytes())
                        release_stream_history(session, count, history_size)
                        count += 1
                        print(min(99, count * 100 // expected), flush=True)
                if video.wait() != 0:
                    raise RuntimeError("FFmpeg falhou ao decodificar o trecho; consulte este log")
            finally:
                if video.poll() is None:
                    video.kill()
                    video.wait()
        if count < max(1, expected - 1):
            raise RuntimeError("Video terminou antes do fim do trecho; resultado descartado")
        partial.replace(output)
        elapsed = time.perf_counter() - ready
        print(f"Analise: {count} quadros em {elapsed:.2f}s ({count / max(elapsed, 1e-6):.1f} fps); "
              f"total: {time.perf_counter() - started:.2f}s", file=sys.stderr, flush=True)
        if device == "cuda":
            print(f"Pico de memoria CUDA alocada: {torch.cuda.max_memory_allocated() / 2**20:.0f} MiB",
                  file=sys.stderr, flush=True)
        print("100", flush=True)
    finally:
        partial.unlink(missing_ok=True)


if __name__ == "__main__":
    # Diagnostics go to a sidecar, never block the editor progress pipe.
    if "--output" in sys.argv:
        sys.stderr = open(sys.argv[sys.argv.index("--output") + 1] + ".log", "w", encoding="utf-8")
    try:
        main()
    except Exception as exc:
        print(f"Recorte IA: {exc}", file=sys.stderr, flush=True)
        sys.exit(1)
