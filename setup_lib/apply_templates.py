"""Apply project-specific source/Dockerfile/handler templates."""

import os

from setup_lib import constants

MAIN_PY_API = """\
from fastapi import FastAPI
from fastapi.responses import JSONResponse

from app.logging_setup import configure_logging, get_logger

configure_logging()
log = get_logger(__name__)

app = FastAPI()


@app.get("/ping")
async def ping() -> JSONResponse:
    return JSONResponse(content={"message": "pong"})


@app.get("/healthcheck")
async def healthcheck() -> JSONResponse:
    return JSONResponse(status_code=200, content={"status": "ok"})


@app.get("/live")
async def live() -> JSONResponse:
    return JSONResponse(status_code=200, content={"status": "live"})


@app.get("/ready")
async def ready() -> JSONResponse:
    return JSONResponse(status_code=200, content={"status": "ready"})
"""

MAIN_PY_TASK = """\
from app.logging_setup import configure_logging, get_logger

configure_logging()
log = get_logger(__name__)


def main() -> None:
    log.info("hello_world")
    print("Hello World")


if __name__ == "__main__":
    main()
"""

TEST_MAIN_API = """\
from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app)


def test_ping():
    response = client.get("/ping")
    assert response.status_code == 200
    assert response.json() == {"message": "pong"}


def test_healthcheck():
    assert client.get("/healthcheck").status_code == 200
"""

TEST_MAIN_TASK = """\
from app.main import main


def test_main():
    main()
"""

DOCKERFILE_CMD_API = (
    "# Expose the port the app will run on\n"
    "EXPOSE 8080\n"
    "# Command to run the application using Uvicorn\n"
    'CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8080", '
    '"--workers", "4", "--loop", "uvloop", "--http", "httptools", "--log-config", "logging_config.json"]\n'
)


DOCKERFILE_CMD_TASK = 'CMD ["python", "-m", "app.main"]\n'


def apply_main_py(app_type):
    content = MAIN_PY_API if app_type in ("api", "internal_api") else MAIN_PY_TASK
    with open(constants.MAIN_PY_PATH, "w", encoding="utf-8") as f:
        f.write(content)
    if app_type in ("api", "internal_api"):
        print("Enabled FastAPI in app/main.py (/ping, /healthcheck, /live, /ready)")
    else:
        print("Enabled task main in app/main.py")


def apply_main_test(app_type):
    """Keep the starter test in step with app/main.py, so the generated project's CI passes."""
    content = TEST_MAIN_API if app_type in ("api", "internal_api") else TEST_MAIN_TASK
    with open(constants.MAIN_TEST_PATH, "w", encoding="utf-8") as f:
        f.write(content)
    print("Wrote tests/unit/app/main_test.py")


def apply_dockerfile(app_type):
    if not os.path.isfile(constants.DOCKERFILE_PATH):
        return
    with open(constants.DOCKERFILE_PATH, encoding="utf-8") as f:
        lines = f.readlines()

    # Replace everything after "USER app" (or "COPY app" if there is no USER line). Cutting any
    # earlier would drop the USER line and run the container as root.
    cut_idx = None
    for prefix in ("USER ", "COPY app"):
        matches = [i for i, line in enumerate(lines) if line.strip().startswith(prefix)]
        if matches:
            cut_idx = matches[-1] + 1
            break
    if cut_idx is None:
        return

    new_tail = "\n" + (DOCKERFILE_CMD_API if app_type in ("api", "internal_api") else DOCKERFILE_CMD_TASK)
    with open(constants.DOCKERFILE_PATH, "w", encoding="utf-8") as f:
        f.writelines(lines[:cut_idx])
        f.write(new_tail)
    print(f"Updated Dockerfile CMD for '{app_type}'")
