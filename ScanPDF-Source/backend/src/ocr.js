import {spawn} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {ApiError} from './errors.js';

export const MAX_OCR_IMAGE = 6 * 1024 * 1024;
export const ocrUnavailable = () => new ApiError(
  503, 'OCR_UNAVAILABLE', 'OCR trực tuyến chưa sẵn sàng. Vui lòng thử lại hoặc lưu PDF dạng ảnh.',
);

function workerClient(base, token) {
  const headers = token ? {Authorization: `Bearer ${token}`} : {};
  return {
    async ready() {
      try {
        const response = await fetch(base + '/health', {
          headers, redirect: 'error', signal: AbortSignal.timeout(token ? 8000 : 1500),
        });
        return response.ok && (await response.json()).status === 'ok';
      } catch {
        return false;
      }
    },
    async recognize(image) {
      let response, body;
      try {
        response = await fetch(base + '/recognize', {
          method: 'POST', headers: {...headers, 'Content-Type': 'image/jpeg'},
          body: image, redirect: 'error', signal: AbortSignal.timeout(100_000),
        });
        body = await response.json();
      } catch {
        throw ocrUnavailable();
      }
      if (response.status === 422) {
        throw new ApiError(422, 'OCR_INVALID_IMAGE', 'Ảnh không hợp lệ hoặc vượt giới hạn kích thước.');
      }
      if ([401, 403, 503, 504].includes(response.status)) throw ocrUnavailable();
      if (!response.ok || !Array.isArray(body.lines)) {
        throw new ApiError(502, 'OCR_FAILED', 'Không thể đọc chữ trên trang này.');
      }
      return body.lines;
    },
  };
}

export function startOcr({python, workerUrl, workerToken}) {
  if (workerUrl || workerToken) {
    const url = URL.parse(workerUrl ?? '');
    if (url?.protocol !== 'https:' || url.href !== url.origin + '/' ||
        !/^[a-f0-9]{64}$/.test(workerToken ?? '')) {
      throw new Error('OCR_WORKER_URL cần là origin HTTPS và OCR_WORKER_TOKEN cần có 64 ký tự hex.');
    }
    return workerClient(url.origin, workerToken);
  }
  if (!python) return null;
  const workerScript = fileURLToPath(new URL('../ocr/worker.py', import.meta.url));
  const env = Object.fromEntries(Object.entries(process.env).filter(([name]) =>
    !/^(SUPABASE_|SCANPDF_TEST_|OCR_WORKER_)/i.test(name),
  ));
  let child, restart, stopped = false;
  function start() {
    child = spawn(python, ['-u', workerScript], {env, stdio: ['ignore', 'ignore', 'inherit']});
    child.once('error', () => console.warn('ScanPDF OCR: không thể khởi động worker.'));
    child.once('close', () => {
      child = undefined;
      if (!stopped) restart = setTimeout(start, 5000).unref();
    });
  }
  start();
  return {
    ...workerClient('http://127.0.0.1:18081'),
    stop() {
      stopped = true;
      clearTimeout(restart);
      child?.kill();
    },
  };
}
