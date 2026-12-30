# Home Energy Coach API - one small container (one Uvicorn worker, see TECH_STACK_AND_SUSTAINABILITY.md)
FROM python:3.12-slim
WORKDIR /app
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 PIP_NO_CACHE_DIR=1
COPY requirements.txt .
RUN pip install -r requirements.txt
COPY app ./app
EXPOSE 8080
# Settings come from environment variables (docker run --env-file .env), never from a baked-in config.ini
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8080", "--workers", "1"]
