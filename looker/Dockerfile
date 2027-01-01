# Looks at pictures and films for NocturneServer. No network needed, no keys, nothing stored.
FROM python:3.13-slim-trixie
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg tini && rm -rf /var/lib/apt/lists/*
COPY requirements.txt /app/
RUN pip install --no-cache-dir --disable-pip-version-check -r /app/requirements.txt
COPY models /app/models
COPY *.py /app/
WORKDIR /app
USER 1000:1000
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 OPENCV_LOG_LEVEL=ERROR
EXPOSE 3243
# Clears away what is left of a film that was dropped in the middle.
ENTRYPOINT ["tini", "--"]
CMD ["python", "looker.py"]
