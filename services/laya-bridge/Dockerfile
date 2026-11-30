FROM python:3.11-slim
WORKDIR /app
COPY bridge.py /app/bridge.py
COPY report.py /app/report.py
USER 10001:10001
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
ENTRYPOINT ["python", "/app/bridge.py"]
