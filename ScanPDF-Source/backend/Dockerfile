FROM node:24.22.2-bookworm-slim AS node_runtime
FROM python:3.12-slim-bookworm AS ocr_worker

RUN apt-get update && apt-get install -y --no-install-recommends libgl1 libglib2.0-0 libgomp1 \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --create-home scanpdf \
    && mkdir -p /app /opt/models /opt/paddle-cache \
    && chown -R scanpdf /app /opt/models /opt/paddle-cache
ENV PADDLE_PDX_CACHE_HOME=/opt/paddle-cache \
    HF_HOME=/opt/paddle-cache/huggingface \
    PYTHONUNBUFFERED=1
WORKDIR /app
COPY ocr/requirements.txt ocr/requirements.txt
RUN python -m pip install --no-cache-dir -r ocr/requirements.txt
COPY --chown=scanpdf ocr/worker.py ocr/worker.py
USER scanpdf
RUN python ocr/worker.py --prepare
ENV OCR_WORKER_HOST=0.0.0.0
EXPOSE 18081
CMD ["python", "ocr/worker.py"]

FROM ocr_worker AS standalone
COPY --from=node_runtime /usr/local/bin/node /usr/local/bin/node
COPY --from=node_runtime /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
ENV HOST=0.0.0.0 \
    NODE_ENV=production \
    OCR_PYTHON=python \
    OCR_WORKER_HOST=127.0.0.1
COPY --chown=scanpdf package.json package-lock.json ./
RUN node /usr/local/lib/node_modules/npm/bin/npm-cli.js ci --omit=dev
COPY --chown=scanpdf src/ src/
CMD ["node", "src/server.js"]
