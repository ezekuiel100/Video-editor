import io
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from worker import analysis_size, bundled_model, mask_image, read_frame, release_stream_history


class StreamingTests(unittest.TestCase):
    def test_installed_models_never_fall_back_to_download(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            with patch("worker.__file__", str(root / "worker.py")):
                self.assertIsNone(bundled_model("fast"))
                runtime = root / "cutout-runtime"
                runtime.mkdir()
                (runtime / "python312._pth").touch()
                with patch("worker.sys.executable", str(runtime / "python.exe")):
                    with self.assertRaisesRegex(RuntimeError, "Reinstale"):
                        bundled_model("fast")
                model = root / "models" / "fast"
                model.mkdir(parents=True)
                with self.assertRaisesRegex(RuntimeError, "Reinstale"):
                    bundled_model("fast")
                for name in ("config.json", "preprocessor_config.json", "model.safetensors"):
                    (model / name).touch()
                self.assertEqual(bundled_model("fast"), model)
                with self.assertRaisesRegex(RuntimeError, "Reinstale"):
                    bundled_model("detailed")

    def test_analysis_preserves_detail_for_portrait_and_landscape(self):
        self.assertEqual(analysis_size(256, 512), (512, 1024))
        self.assertEqual(analysis_size(512, 288), (1024, 576))
        self.assertEqual(analysis_size(1024, 1024), (1024, 1024))

    def test_contour_retains_thin_parts_and_solid_interiors(self):
        import numpy as np
        import torch

        # A narrow foreground strip with a sloped contour. Its interior must
        # stay opaque; antialiasing must not spread outside the contour cells.
        logits = torch.tensor([[[[-4., -2., 2., 4.], [-4., -2., 2., 4.]]]])
        alpha = np.asarray(mask_image(logits, 5, 3))
        self.assertEqual(alpha.shape, (3, 5))
        self.assertTrue(np.all(alpha[:, :2] == 0))
        self.assertTrue(np.all(alpha[:, 3:] == 255))
        self.assertTrue(np.all((alpha[:, 2] > 0) & (alpha[:, 2] < 255)))
        for value, expected in ((-10., 0), (10., 255)):
            self.assertTrue(np.all(np.asarray(mask_image(torch.full((1, 1, 4, 4), value), 5, 3)) == expected))

    def test_read_requires_complete_frames(self):
        self.assertEqual(read_frame(io.BytesIO(b"abc"), 3), b"abc")
        self.assertIsNone(read_frame(io.BytesIO(b""), 3))
        with self.assertRaises(RuntimeError):
            read_frame(io.BytesIO(b"ab"), 3)

    def test_history_preserves_time_and_prompt_with_bounded_memory(self):
        prompt = object()
        session = SimpleNamespace(processed_frames={}, output_dict_per_obj={
            0: {"cond_frame_outputs": {0: prompt}, "non_cond_frame_outputs": {}}})
        history = session.output_dict_per_obj[0]["non_cond_frame_outputs"]
        for i in range(200):
            session.processed_frames[i] = bytearray(1024)
            if i:
                history[i] = object()
            release_stream_history(session, i, 16)
            self.assertEqual(len(session.processed_frames), i + 1)
            self.assertTrue(all(v is None for v in session.processed_frames.values()))
            self.assertIs(session.output_dict_per_obj[0]["cond_frame_outputs"][0], prompt)
            self.assertEqual(set(history), set(range(max(1, i - 15), i + 1)))


if __name__ == "__main__":
    unittest.main()
