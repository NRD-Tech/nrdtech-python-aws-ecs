"""Config file parsing and writers."""

import os

from setup_lib import constants


def _parse_export_file(path):
    """Parse shell ``export KEY=value`` lines into a dict (quotes stripped)."""
    out = {}
    if not os.path.isfile(path):
        return out
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line.startswith("export ") or "=" not in line:
                continue
            rest = line[7:].strip()
            key, _, val = rest.partition("=")
            key = key.strip()
            val = val.strip().strip('"').strip("'")
            if key:
                out[key] = val
    return out


def read_current_config():
    current = {}
    g = _parse_export_file(constants.CONFIG_GLOBAL)
    if g:
        current["app_name"] = g.get("APP_IDENT_WITHOUT_ENV", "")
        current["project_name"] = g.get("PROJECT_NAME", "") or g.get("APP_IDENT_WITHOUT_ENV", "")
        current["manage_project_resource_group"] = g.get("MANAGE_PROJECT_RESOURCE_GROUP", "")
        current["terraform_state_bucket"] = g.get("TERRAFORM_STATE_BUCKET", "")
        current["aws_region"] = g.get("AWS_DEFAULT_REGION", "us-west-2")
        current["aws_role_arn"] = g.get("AWS_ROLE_ARN", "")
        current["app_cpu"] = g.get("APP_CPU", "256")
        current["app_memory"] = g.get("APP_MEMORY", "512")
        current["launch_type"] = g.get("LAUNCH_TYPE", "FARGATE")
        current["cpu_architecture"] = g.get("CPU_ARCHITECTURE", "X86_64")
        raw_tt = g.get("trigger_type", "ecs_eventbridge")
        current["app_type"] = constants.TRIGGER_TYPE_REVERSE.get(raw_tt, "scheduled")
        current["vpc_name"] = g.get("VPC_NAME", "")
        current["github_approval_mode"] = g.get("GITHUB_APPROVAL_MODE", constants.DEFAULT_APPROVAL_MODE)
        current["github_org"] = g.get("GITHUB_ORG", "")
    s = _parse_export_file(constants.CONFIG_STAGING)
    if s:
        current["api_root_domain"] = s.get("API_ROOT_DOMAIN", "")
        current["api_domain_staging"] = s.get("API_DOMAIN", "")
        current["min_count"] = s.get("MIN_COUNT", "1")
        current["max_count_staging"] = s.get("MAX_COUNT", "2")
    p = _parse_export_file(constants.CONFIG_PROD)
    if p:
        current["api_domain_prod"] = p.get("API_DOMAIN", "")
        current["max_count_prod"] = p.get("MAX_COUNT", "2")
    return current


def write_config_global(args):
    vpc_line = (
        f"export VPC_NAME={args.vpc_name}\n" if getattr(args, "vpc_name", "") else "# export VPC_NAME=my-standard-vpc\n"
    )
    trigger = constants.TRIGGER_TYPE_MAP.get(args.app_type, "ecs_eventbridge")
    project_name = getattr(args, "project_name", "") or args.app_name
    manage_project_rg = getattr(args, "manage_project_resource_group", "")
    if not manage_project_rg:
        manage_project_rg = "true" if project_name == args.app_name else "false"
    github_org = getattr(args, "github_org", "") or ""
    approval_mode = getattr(args, "github_approval_mode", "") or constants.DEFAULT_APPROVAL_MODE
    content = """\
#########################################################
# Configuration
#########################################################
# Used to identify this repository in AWS resources | allowed characters: a-zA-Z0-9-_
# NOTE: This must be no longer than 20 characters long
# Also used as the Repository cost-allocation tag
export APP_IDENT_WITHOUT_ENV={app_name}
export APP_IDENT="${{APP_IDENT_WITHOUT_ENV}}-${{ENVIRONMENT}}"
export TERRAFORM_STATE_IDENT=$APP_IDENT

# Project name for cross-repository cost/resource grouping (Cost Explorer tag: Project).
# Use the same PROJECT_NAME on related repos (e.g. backend + frontend).
export PROJECT_NAME={project_name}

# When true, this stack creates rg-project-{{PROJECT_NAME}}-{{ENVIRONMENT}}.
# Set true on exactly one repo per Project+Environment (usually the "primary" repo).
export MANAGE_PROJECT_RESOURCE_GROUP={manage_project_resource_group}

# This is the AWS S3 bucket in which you are storing your terraform state files
# - This must exist before deploying
export TERRAFORM_STATE_BUCKET={terraform_state_bucket}

# This is the AWS region in which the application will be deployed
export AWS_DEFAULT_REGION={aws_region}
export AWS_REGION=${{AWS_DEFAULT_REGION}}

# OIDC Deployment role
export AWS_ROLE_ARN={aws_role_arn}
export AWS_WEB_IDENTITY_TOKEN_FILE=$(pwd)/web-identity-token

# GitHub Actions deploy gating (see .github/workflows/github_flow.yml)
#   dispatch    — Team-safe default: plan on push/release; apply via workflow_dispatch
#   environment — Enterprise: apply jobs wait on Environment required reviewers
export GITHUB_ORG={github_org}
export GITHUB_APPROVAL_MODE={github_approval_mode}

# Optional: email for CloudWatch alarm SNS subscription (prod)
# export ALERT_EMAIL=ops@example.com

# ECS Task cpu and memory settings
export APP_CPU={app_cpu}  # cpu
export APP_MEMORY={app_memory}  # memory in MB

# This is either EC2, FARGATE, or FARGATE_SPOT
export LAUNCH_TYPE={launch_type}

# Must be one of these: X86_64, ARM64
# NOTE: If deploying to EC2 you must choose the same architecture as your instances
# NOTE2: Only GitHub supports ARM64 builds - Bitbucket doesn't
export CPU_ARCHITECTURE={cpu_architecture}

# ECS trigger type: ecs_api_service | ecs_internal_api_service | ecs_background_service | ecs_eventbridge
export trigger_type={trigger_type}

# Optional: set VPC_NAME to a tag:Name value to use a custom VPC; leave unset for default VPC
{vpc_line}
# Task egress defaults to TCP 443 anywhere plus everything inside the VPC. Add other ports here.
# export TASK_EXTRA_EGRESS_RULES='[{{description="External Postgres",from_port=5432,to_port=5432,protocol="tcp",cidr_blocks=["203.0.113.10/32"]}}]'

# The task can read secrets named ${{APP_IDENT}}/* and has no S3 access until you name buckets.
# export TASK_S3_BUCKETS='["my-bucket"]'
# export TASK_SECRET_ARNS='["arn:aws:secretsmanager:us-west-2:123456789012:secret:shared/db-??????"]'

#########################################################
# Create code hash
#########################################################
export CODE_HASH_FILE=code_hash.txt
docker run --rm -v $(pwd):/workdir -w /workdir alpine:3.25 sh -c \\
  "apk add --no-cache findutils coreutils && \\
   find . -type f -path './.git*' -prune -o -path './.github*' -prune -o \\( -name '*.py' -o -name '*.sh' -o -name 'Dockerfile' -o -name 'pyproject.toml' -o -name 'poetry.lock' -o -name 'config.*' \\) \\
   -exec md5sum {{}} + | sort | md5sum | cut -d ' ' -f1 > terraform/main/${{CODE_HASH_FILE}}"
"""
    with open(constants.CONFIG_GLOBAL, "w", encoding="utf-8") as f:
        f.write(
            content.format(
                app_name=args.app_name,
                project_name=project_name,
                manage_project_resource_group=manage_project_rg,
                terraform_state_bucket=args.terraform_state_bucket,
                aws_region=args.aws_region,
                aws_role_arn=args.aws_role_arn,
                github_org=github_org,
                github_approval_mode=approval_mode,
                app_cpu=args.app_cpu,
                app_memory=args.app_memory,
                launch_type=args.launch_type,
                cpu_architecture=args.cpu_architecture,
                trigger_type=trigger,
                vpc_line=vpc_line,
            )
        )
    print("Wrote config.global")


def write_config_staging(args):
    api_root = getattr(args, "api_root_domain", "") or "example.com"
    api_staging = getattr(args, "api_domain_staging", "") or "api-staging.example.com"
    content = """\
# NOTE: Variables set in here will activate only in a staging environment
# export EXAMPLE_VAR="Hello from staging"

# Optional: per-environment VPC override (tag:Name); most clients use default VPC or config.global
# export VPC_NAME=Dev

####################################################################################################
# API Service Configuration (only needed for app type 'api')
# * The root domain MUST already exist in Route53 in your AWS account
####################################################################################################
export API_ROOT_DOMAIN={api_root_domain}
export API_DOMAIN={api_domain_staging}

# Number of tasks in an ECS Service
export MIN_COUNT={min_count}
export MAX_COUNT={max_count}
"""
    with open(constants.CONFIG_STAGING, "w", encoding="utf-8") as f:
        f.write(
            content.format(
                api_root_domain=api_root,
                api_domain_staging=api_staging,
                min_count=getattr(args, "min_count", "1"),
                max_count=getattr(args, "max_count_staging", "2"),
            )
        )
    print("Wrote config.staging")


def write_config_prod(args):
    api_root = getattr(args, "api_root_domain", "") or "example.com"
    api_prod = getattr(args, "api_domain_prod", "") or "api.example.com"
    content = """\
# NOTE: Variables set in here will activate only in a production environment
# export EXAMPLE_VAR="Hello from production"

# Optional: per-environment VPC override (tag:Name); most clients use default VPC or config.global
# export VPC_NAME=Prod

####################################################################################################
# API Service Configuration (only needed for app type 'api')
# * The root domain MUST already exist in Route53 in your AWS account
####################################################################################################
export API_ROOT_DOMAIN={api_root_domain}
export API_DOMAIN={api_domain_prod}

# Number of tasks in an ECS Service
export MIN_COUNT={min_count}
export MAX_COUNT={max_count}
"""
    with open(constants.CONFIG_PROD, "w", encoding="utf-8") as f:
        f.write(
            content.format(
                api_root_domain=api_root,
                api_domain_prod=api_prod,
                min_count=getattr(args, "min_count", "1"),
                max_count=getattr(args, "max_count_prod", "2"),
            )
        )
    print("Wrote config.prod")
