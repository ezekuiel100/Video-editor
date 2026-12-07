"""Exercise both packaged models with no network, external Python or HF cache."""
import argparse
import contextlib
import io
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True, type=Path)
    parser.add_argument("--ffmpeg", required=True)
    args = parser.parse_args()
    root = args.root.resolve()
    for entry in sys.path:
        if not Path(entry).resolve().is_relative_to(root):
            raise RuntimeError(f"External Python search path in portable runtime: {entry}")

    def no_network(*args, **kwargs):
        raise RuntimeError("Network use is forbidden in the offline bundle test")

    socket.socket.connect = no_network
    socket.socket.connect_ex = no_network
    socket.create_connection = no_network
    with tempfile.TemporaryDirectory(prefix="cutout-offline-") as temp:
        temp = Path(temp)
        os.environ["HF_HOME"] = str(temp / "empty-hf-cache")
        os.environ["HF_HUB_OFFLINE"] = "1"
        os.environ["TRANSFORMERS_OFFLINE"] = "1"
        import numpy as np
        import worker

        if not Path(worker.__file__).resolve().is_relative_to(root):
            raise RuntimeError("Test must use the packaged worker")
        video = temp / "fixture.mp4"
        subprocess.run([args.ffmpeg, "-v", "error", "-y", "-f", "lavfi", "-i",
            "color=blue:s=256x256:d=0.2:r=15,drawbox=x=80:y=30:w=100:h=190:color=red:t=fill",
            "-c:v", "libx264", str(video)], check=True)
        for quality, side in (("fast", 512), ("detailed", 1024)):
            output = temp / f"{quality}.gray"
            sys.argv = ["worker", "--input", str(video), "--output", str(output),
                "--ffmpeg", args.ffmpeg, "--width", str(side), "--height", str(side),
                "--begin", "0", "--duration", "0.2", "--points", "0.5,0.5,1", "--quality", quality]
            progress = io.StringIO()
            with contextlib.redirect_stdout(progress):
                worker.main()
            mask = np.fromfile(output, dtype=np.uint8).reshape(3, side, side)
            if progress.getvalue().splitlines()[-1] != "100":
                raise RuntimeError("Incomplete progress protocol")
            if not np.all(mask[:, side // 2, side // 2] > 200) or not np.all(mask[:, 10, 10] < 30):
                raise RuntimeError(f"Incorrect {quality} segmentation")
            print(f"Offline {quality}: 3 frames, {side}x{side}, correct foreground/background", flush=True)
    print("Portable Python and both SAM2 models verified offline.", flush=True)


if __name__ == "__main__":
    main()
