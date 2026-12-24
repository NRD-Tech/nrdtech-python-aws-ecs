# Python AWS ECS App

Template for a **Python 3.15** app running on **AWS ECS (Fargate)**. The app is packaged as a Docker image (ECR) and can run in one of these modes, selected by `trigger_type`:

- **ecs_eventbridge** – Scheduled task: EventBridge cron runs the ECS task (with optional SQS DLQ).
- **ecs_api_service** (legacy alias `ecs_service`) – Always-on service: ECS Service behind a public Application Load Balancer (optional HTTPS + Route53 when `API_DOMAIN` / `API_ROOT_DOMAIN` are set).
- **ecs_internal_api_service** – Internal API: same as above, but the ALB is **internal**, placed in private subnets, and only reachable from inside the VPC (service-to-service calls from ECS, EC2, or VPC-attached Lambda).
- **ecs_background_service** – Always-on worker: ECS Service with no ALB.

## Technology stack

- Python 3.15, Poetry
- Docker
- Terraform (bootstrap + main; state in S3)
- GitHub Actions (test, deploy staging/prod, destroy via tags)

## Local development

### Prerequisites

- Python 3.15 and Poetry

```bash
# macOS
brew install python@3.15 pipx
pipx install poetry==2.5.3
poetry config virtualenvs.in-project true
```

### One-time setup

```bash
poetry env use python3.15
poetry install
```

Create `.env` in the project root with at least:

```
PYTHONPATH=app
```

### Run app locally

Default (basic task):

```bash
poetry run python -m app.main
```

If you chose an API app type in `setup.py`:

```bash
poetry run uvicorn app.main:app --host 0.0.0.0 --port 8080 --reload
```

### Run tests

```bash
poetry run pytest tests/unit
```

---

## AWS deployment

### Prerequisites

- AWS account with OIDC role and S3 bucket for Terraform state (e.g. [NRD-Tech Terraform Bootstrap](https://github.com/NRD-Tech/nrdtech-terraform-aws-account-bootstrap)).
- VPC with separate public and private subnets (detected via `map-public-ip-on-launch`; resources fall back to all VPC subnets when one side is empty, e.g. the default VPC).
- Docker running (for local deploys; image is built and pushed by Terraform).

### Configure

Run `python3 setup.py` (recommended), or edit **`config.global`** by hand. At minimum set:

- `APP_IDENT_WITHOUT_ENV` – Short app name (e.g. `my-app`).
- `TERRAFORM_STATE_BUCKET` – S3 bucket for Terraform state.
- `AWS_DEFAULT_REGION` – e.g. `us-west-2`.
- `AWS_ROLE_ARN` – OIDC role ARN for the pipeline.
- `LAUNCH_TYPE` – `FARGATE` or `FARGATE_SPOT`.
- `trigger_type` – `ecs_eventbridge` (scheduled), `ecs_api_service` (public ALB + service), `ecs_internal_api_service` (internal ALB + service, VPC-only), or `ecs_background_service` (service, no ALB).
- `APP_CPU` / `APP_MEMORY` – Task size (e.g. `256` / `512`).
- `CPU_ARCHITECTURE` – `X86_64` or `ARM64`.
- Optional: `VPC_NAME` – tag:Name of a custom VPC; leave unset for the default VPC.

In **`config.staging`** and **`config.prod`** set `MIN_COUNT` / `MAX_COUNT` (service task counts for auto-scaling) and `API_DOMAIN` / `API_ROOT_DOMAIN` when using a custom domain with an API trigger.

Trigger type is controlled only by `trigger_type`; no need to comment or uncomment Terraform files.

### Deploy from your machine

- **Staging:** `ENVIRONMENT=staging ./deploy.sh`
- **Production:** `ENVIRONMENT=prod ./deploy.sh`
- **Destroy:** `ENVIRONMENT=staging ./deploy.sh -d` or `ENVIRONMENT=prod ./deploy.sh -d`

### Deploy via GitHub Actions

`setup.py --enable-github-workflow` turns the workflow on (or rename `.github/workflows/github_flow.yml.disabled` to `github_flow.yml`). It reads the role and region from `config.global`.

| Event | What runs |
|-------|-----------|
| Pull request to `main` | Tests, Terraform scan, and a staging plan posted as a PR comment |
| Push to `main` | Tests, Terraform scan, and a staging plan |
| Publish a GitHub release (`./create-release.sh`) | Tests and a production plan |
| Actions → Run workflow | Deploys or destroys the environment you pick |
| Push a tag `destroy-staging-*` / `destroy-prod-*` | Destroys that environment |
| Every Monday | Drift check on staging and production |

`GITHUB_APPROVAL_MODE` in `config.global` decides how plans get applied:

- `dispatch` (default): a push or release only plans. To apply, use **Actions → Run workflow**. Production only runs from `main` or a `v*` tag.
- `environment`: a push or release also applies, after approval on the `staging` / `production` GitHub Environment. **Add required reviewers to both environments first.** Without them GitHub does not pause, and the apply runs straight away.

Destroy tags also go through those environments, so without required reviewers anyone who can push a tag can destroy production.

---

## Run Docker image locally (ECS-style)

Build and run the same image that ECS uses (replace with your ECR URL and region):

```bash
aws ecr get-login-password --region us-west-2 | \
  docker login --username AWS --password-stdin <account>.dkr.ecr.us-west-2.amazonaws.com

docker run --rm -p 8080:8080 <account>.dkr.ecr.us-west-2.amazonaws.com/<app_ident>_repository:latest
```

For the default task image: container runs and exits. For FastAPI: `curl http://localhost:8080/ping`.

## Inspect Docker image

```bash
docker inspect <account>.dkr.ecr.<region>.amazonaws.com/<app_ident>_repository:latest
```

---

## Poetry cheat sheet

| Action                | Command |
|-----------------------|--------|
| Install dependencies  | `poetry install` |
| Run script            | `poetry run python -m app.main` |
| Run tests             | `poetry run pytest tests/unit` |
| Add dependency        | `poetry add <package>` |
| Add dev dependency    | `poetry add --group dev <package>` |
| Update dependencies   | `poetry update` |
| Check for updates     | `poetry show --outdated --top-level` |

---

## Misc

### Proprietary use

This project is under the MIT License. You may use it as a base for proprietary work; replace the LICENSE file and optionally add a NOTICE file as needed.

### CodeArtifact (private Python packages)

One-time: add the CodeArtifact source to `pyproject.toml` (see [Poetry docs](https://python-poetry.org/docs/repositories/)).

Daily: obtain token and configure auth:

```bash
export CODEARTIFACT_TOKEN=$(aws codeartifact get-authorization-token --domain <domain> --domain-owner <account> --query authorizationToken --output text)
poetry config http-basic.<domain> aws $CODEARTIFACT_TOKEN
```

### Private packages in the image build

In `config.global`, export `CODEARTIFACT_TOKEN` (the `get-authorization-token` command above prints it). In the `Dockerfile`, swap the `poetry install` step for the commented version below it. The token reaches the build as a BuildKit secret and is not stored in the image.

### Architecture

See **`architecture.md`** in the repo root for diagrams and a short architecture description.

## Security defaults

- **Network:** tasks accept traffic only from the load balancer. They can reach port 443 anywhere and everything inside the VPC. Open other ports with `TASK_EXTRA_EGRESS_RULES`.
- **Public API:** `ecs_api_service` is open to the internet and the starter routes have no authentication. Limit callers with `API_ALLOWED_CIDRS`, or add authentication in the app. Set `API_DOMAIN` too: with it, HTTP redirects to HTTPS; without it, the API is plain HTTP.
- **AWS access:** the task can read secrets named `${APP_IDENT}/*` and has no S3 access. Grant more by name with `TASK_SECRET_ARNS` and `TASK_S3_BUCKETS`.
- **Container user:** the app runs as the non-root user `app`.
- **Images:** base images are pinned to a version, and the Docker build token for private packages is passed as a BuildKit secret, so it never lands in an image layer or a Terraform plan.
- **Logs:** CloudWatch logs are kept for `LOG_RETENTION_DAYS` (default 90).
- **Providers:** `terraform/main/.terraform.lock.hcl` is committed so every machine uses the same provider builds. After changing a version constraint, refresh it with:

  ```bash
  cd terraform/main && terraform init -backend=false -upgrade && terraform providers lock -platform=linux_amd64 -platform=linux_arm64 -platform=darwin_amd64 -platform=darwin_arm64 -platform=windows_amd64
  ```

## Encryption defaults

- **Load balancer:** `ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09`: TLS 1.3 and 1.2 with forward-secret ciphers only, plus hybrid post-quantum (ML-KEM) key exchange for clients that offer it.
- **Outbound calls:** the `python:3.15-slim` image ships OpenSSL 3.5, which offers post-quantum key exchange by default. Nothing to configure.
- **At rest:** the ECR repository and the SQS queue are encrypted with AES-256, set explicitly in Terraform. Images are scanned on push.
