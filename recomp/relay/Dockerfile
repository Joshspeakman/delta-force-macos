# dfrelay in a container (Fly.io and Edgegap build this; no local Docker needed for Fly). Standard library only.
FROM python:3.13-slim
COPY dfrelay.py /app/dfrelay.py
USER nobody
EXPOSE 3568/udp
# (On Fly.io it binds fly-global-services by itself, as Fly's UDP needs: FLY_APP_NAME is set there.)
CMD ["python3", "-u", "/app/dfrelay.py", "--port", "3568"]
