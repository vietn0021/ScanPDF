import {createApp} from './app.js';
import {startOcr} from './ocr.js';
import {supabaseServices} from './supabase.js';

const {SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY, SUPABASE_SECRET_KEY, SUPABASE_EMAIL_REDIRECT_URL,
  HOST = '127.0.0.1', PORT = '3000'} = process.env;
if (!SUPABASE_URL || !SUPABASE_PUBLISHABLE_KEY || !SUPABASE_SECRET_KEY) {
  throw new Error('Điền SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY và SUPABASE_SECRET_KEY trong backend/.env.');
}
const url = new URL(SUPABASE_URL);
if (url.protocol !== 'https:' && !(url.protocol === 'http:' && ['localhost', '127.0.0.1'].includes(url.hostname))) {
  throw new Error('SUPABASE_URL phải dùng HTTPS hoặc HTTP cục bộ.');
}
if (!/^\d+$/.test(PORT) || Number(PORT) < 1 || Number(PORT) > 65535) throw new Error('PORT không hợp lệ.');
const services = supabaseServices({
  url: url.origin, publishableKey: SUPABASE_PUBLISHABLE_KEY,
  secretKey: SUPABASE_SECRET_KEY, emailRedirect: SUPABASE_EMAIL_REDIRECT_URL,
});
const ocr = startOcr({
  python: process.env.OCR_PYTHON,
  workerUrl: process.env.OCR_WORKER_URL,
  workerToken: process.env.OCR_WORKER_TOKEN,
});
const app = createApp({...services, ocr});
let cleaning = false;
async function cleanupExpiredUploads() {
  if (cleaning) return;
  cleaning = true;
  try {
    const failed = await services.documents.cleanupExpired();
    if (failed) console.warn('ScanPDF: một số lượt tải hết hạn sẽ được dọn lại.');
  } catch {
    console.warn('ScanPDF: chưa thể dọn lượt tải hết hạn.');
  } finally {
    cleaning = false;
  }
}
setInterval(cleanupExpiredUploads, 60 * 60 * 1000).unref();
void cleanupExpiredUploads();
const server = app.listen(Number(PORT), HOST, () => console.log(`ScanPDF API: http://${HOST}:${PORT}/v1`));
for (const signal of ['SIGTERM', 'SIGINT']) {
  process.once(signal, () => {
    ocr?.stop?.();
    server.close();
  });
}
