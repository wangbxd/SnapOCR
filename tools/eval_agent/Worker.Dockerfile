FROM python:3.11-slim
WORKDIR /worker
COPY worker-requirements.txt .
RUN python -m pip install --no-cache-dir -r worker-requirements.txt
COPY auto_tune.py supabase-root-2021.crt ./
USER 65534:65534
CMD ["python", "-u", "auto_tune.py", "--listen"]
