# Multi-stage build: install deps in builder, run as non-root in runtime.
FROM python:3.15-slim AS builder

# Same path as the runtime stage: the venv's console scripts (uvicorn) hard-code it.
WORKDIR /app

RUN pip install --no-cache-dir poetry==2.5.3

COPY pyproject.toml poetry.lock ./
RUN poetry config virtualenvs.in-project true && \
    poetry install --only main --no-interaction --no-ansi --no-root
# Private packages (CodeArtifact): replace the RUN above with this. The token is a BuildKit
# secret, so it never ends up in an image layer. MYDOMAIN is your Poetry source name.
# RUN --mount=type=secret,id=codeartifact_token \
#     poetry config virtualenvs.in-project true && \
#     POETRY_HTTP_BASIC_MYDOMAIN_USERNAME=aws \
#     POETRY_HTTP_BASIC_MYDOMAIN_PASSWORD="$(cat /run/secrets/codeartifact_token)" \
#     poetry install --only main --no-interaction --no-ansi --no-root

FROM python:3.15-slim AS runtime

WORKDIR /app

RUN apt-get update && \
    apt-get upgrade -y && \
    apt-get install -y --no-install-recommends ca-certificates && \
    rm -rf /var/lib/apt/lists/* && \
    groupadd --system app && useradd --system --gid app --home /app --shell /usr/sbin/nologin app

COPY --from=builder /app/.venv /app/.venv
ENV PATH="/app/.venv/bin:${PATH}" \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

COPY logging_config.json ./
COPY app ./app/

USER app

##############################################################################################################
# UN-COMMENT ONE OF THE SECTIONS BELOW (setup.py will rewrite the CMD block)
##############################################################################################################

##############################################################################################################
# Basic Task
##############################################################################################################
CMD ["python", "-m", "app.main"]

##############################################################################################################
# FastAPI App Service
##############################################################################################################
# EXPOSE 8080
# CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8080", "--workers", "4", "--loop", "uvloop", "--http", "httptools", "--log-config", "logging_config.json"]
