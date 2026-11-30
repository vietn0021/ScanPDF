import hashlib
import hmac
import io
import json
import os
import re
import sys
import unicodedata
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from urllib.request import urlretrieve

os.environ.setdefault("PADDLE_PDX_DISABLE_MODEL_SOURCE_CHECK", "True")
os.environ.setdefault("HF_HUB_DISABLE_TELEMETRY", "1")

import cv2
import numpy as np
from paddleocr import PaddleOCR
from PIL import Image

MAX_BYTES = 6 * 1024 * 1024
MAX_SIDE = 2400
MODEL = "tieubaoca/pp-ocrv6-medium-rec-vietnamese"
REVISION = "edc19ca6890bedb7a68c055d21190b44fc1aaa00"
WEIGHTS_SHA256 = "ebca3d052b80cff3c8f8e20ed3deda2fc7b41cb39fffcc30c68fdbd221b92704"
MODEL_FILES = ("inference.json", "inference.pdiparams", "inference.yml", "ppocr_keys.txt")
MODEL_DIR = Path(os.environ.get("OCR_MODEL_DIR", "/opt/models/ppocrv6-vi"))


def create_pipeline():
    if not all((MODEL_DIR / name).is_file() for name in MODEL_FILES):
        raise FileNotFoundError("OCR model files missing")
    with (MODEL_DIR / "inference.pdiparams").open("rb") as model:
        if hashlib.file_digest(model, "sha256").hexdigest() != WEIGHTS_SHA256:
            raise ValueError("OCR model checksum mismatch")
    return PaddleOCR(
        text_detection_model_name="PP-OCRv6_medium_det",
        text_recognition_model_name="PP-OCRv6_medium_rec",
        text_recognition_model_dir=str(MODEL_DIR),
        device="cpu",
        cpu_threads=2,
        enable_mkldnn=True,
        use_doc_orientation_classify=True,
        use_doc_unwarping=False,
        use_textline_orientation=True,
    )


def read_jpeg(payload):
    with Image.open(io.BytesIO(payload), formats=["JPEG"]) as image:
        if max(image.size) > MAX_SIDE:
            raise ValueError("image size")
        return cv2.cvtColor(np.asarray(image.convert("RGB")), cv2.COLOR_RGB2BGR)


def recognize(pipeline, image):
    response, = pipeline.predict(image)
    height, width = image.shape[:2]
    prepared = response["doc_preprocessor_res"]
    angle = prepared["angle"]
    rotated_height, rotated_width = prepared["output_img"].shape[:2]
    forward = cv2.getRotationMatrix2D((width / 2, height / 2), angle, 1)
    forward[:, 2] += [(rotated_width - width) / 2, (rotated_height - height) / 2]
    inverse = cv2.invertAffineTransform(forward)
    lines = []
    for text, polygon in zip(response["rec_texts"], response["rec_polys"], strict=True):
        text = unicodedata.normalize("NFC", text.strip())[:300]
        if not text:
            continue
        points = np.asarray(polygon) @ inverse[:, :2].T + inverse[:, 2]
        low = np.clip(points.min(axis=0) / [width, height], 0, 1)
        high = np.clip(points.max(axis=0) / [width, height], 0, 1)
        if np.all(high > low):
            lines.append([text, *low.tolist(), *high.tolist()])
        if len(lines) == 250:
            break
    return lines


class OcrHandler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def respond(self, status, body):
        content = json.dumps(body, ensure_ascii=False, allow_nan=False).encode("utf-8")
        try:
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(content)))
            self.end_headers()
            self.wfile.write(content)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        if self.path == "/health":
            if self.authorized():
                self.respond(200, {"status": "ok"})
        else:
            self.respond(404, {})

    def authorized(self):
        token = self.server.token
        if not token or hmac.compare_digest(
            self.headers.get("Authorization", "").encode("latin-1"),
            f"Bearer {token}".encode("ascii"),
        ):
            return True
        self.respond(401, {})
        return False

    def do_POST(self):
        if self.path != "/recognize":
            self.respond(404, {})
            return
        if not self.authorized():
            return
        try:
            size = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            size = 0
        if size < 3 or size > MAX_BYTES or self.headers.get_content_type() != "image/jpeg":
            self.respond(422, {})
            return
        if not self.server.inference_lock.acquire(blocking=False):
            self.respond(503, {})
            return
        try:
            self.connection.settimeout(10)
            try:
                payload = self.rfile.read(size)
                if len(payload) != size:
                    raise ValueError("incomplete image")
                image = read_jpeg(payload)
            except (OSError, ValueError, Image.DecompressionBombError):
                self.respond(422, {})
                return
            try:
                pending = self.server.inference.submit(recognize, self.server.pipeline, image)
                self.respond(200, {"lines": pending.result()})
            except Exception as error:
                print(f"ScanPDF OCR inference: {type(error).__name__}", file=sys.stderr)
                self.respond(500, {})
        finally:
            self.server.inference_lock.release()


if __name__ == "__main__":
    if sys.argv[1:] == ["--prepare"]:
        MODEL_DIR.mkdir(parents=True, exist_ok=True)
        for artifact in MODEL_FILES:
            urlretrieve(f"https://huggingface.co/{MODEL}/resolve/{REVISION}/{artifact}", MODEL_DIR / artifact)
        create_pipeline()
    else:
        host = os.environ.get("OCR_WORKER_HOST", "127.0.0.1")
        token = os.environ.get("OCR_WORKER_TOKEN", "")
        if (token or host != "127.0.0.1") and not re.fullmatch(r"[a-f0-9]{64}", token):
            raise ValueError("OCR_WORKER_TOKEN must contain 64 hex characters")
        # Paddle predictors and oneDNN caches must stay on the same inference thread.
        with ThreadPoolExecutor(max_workers=1) as inference:
            pipeline = inference.submit(create_pipeline).result()
            with ThreadingHTTPServer((host, 18081), OcrHandler) as server:
                server.token = token
                server.pipeline = pipeline
                server.inference = inference
                server.inference_lock = Lock()
                print("ScanPDF OCR ready (configuration D)", file=sys.stderr)
                server.serve_forever()
