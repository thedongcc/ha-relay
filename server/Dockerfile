FROM python:3.12-slim

LABEL org.opencontainers.image.source="https://github.com/thedongcc/ha-relay" \
      org.opencontainers.image.title="HA Relay" \
      org.opencontainers.image.description="Self-hosted relay between the Android app and HAOS add-ons"

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app

COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt

COPY relay ./relay
COPY demo ./demo

RUN useradd --system --uid 10001 --home-dir /app relay \
    && mkdir -p /data \
    && chown -R relay:relay /data

USER relay

ENV RELAY_HOST=0.0.0.0 \
    RELAY_PORT=8080 \
    RELAY_DB_PATH=/data/relay.db

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
    CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/healthz', timeout=3).read()"]

CMD ["python", "-m", "relay"]
