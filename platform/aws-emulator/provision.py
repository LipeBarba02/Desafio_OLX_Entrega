"""Provisionamento local do OLX. Python 3.9+ e AWS CLI v2."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from urllib.request import urlopen
from uuid import UUID

ENDPOINT = "https://127.0.0.1:9297"
BUCKET = "olx-enterprise-snapshots-local"
SERVICES = ("ads-service", "moderation-worker", "ads-query-service", "api-gateway")
EXECUTION_ROLE = "olx-ecs-task-execution"
EXECUTION_ROLE_ARN = f"arn:aws:iam::000000000000:role/{EXECUTION_ROLE}"
EXECUTION_POLICY = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
ECS_TASKS_TRUST = {"Version": "2012-10-17", "Statement": [
    {"Effect": "Allow", "Principal": {"Service": "ecs-tasks.amazonaws.com"}, "Action": "sts:AssumeRole"}]}


def client():
    folder = Path.home() / ".aws/emulator/9297"
    for name in ("ca.pem", "config", "emulator_credentials"):
        if not (folder / name).is_file():
            raise RuntimeError(f"Falta {folder / name}. Confira o volume do emulador.")
    env = {k: v for k, v in os.environ.items() if not k.upper().startswith("AWS_")}
    env.update(AWS_CONFIG_FILE=str(folder / "config"),
               AWS_SHARED_CREDENTIALS_FILE=str(folder / "emulator_credentials"),
               AWS_CA_BUNDLE=str(folder / "ca.pem"), AWS_EC2_METADATA_DISABLED="true",
               AWS_DISABLE_HOST_PREFIX_INJECTION="true", AWS_PAGER="", AWS_MAX_ATTEMPTS="2",
               NO_PROXY="127.0.0.1,localhost", no_proxy="127.0.0.1,localhost")

    def aws(*args, missing=None):
        proc = subprocess.run(["aws", "--endpoint-url", ENDPOINT, "--region", "us-east-1",
                               "--cli-connect-timeout", "3", "--cli-read-timeout", "15",
                               "--output", "json", *args], env=env, capture_output=True, text=True)
        if proc.returncode:
            if missing and f"({missing})" in proc.stderr:
                return None
            raise RuntimeError(proc.stderr.strip())
        return json.loads(proc.stdout or "{}")

    if aws("sts", "get-caller-identity").get("Account") != "000000000000":
        raise RuntimeError("Identidade diferente da conta local esperada.")
    return aws


def repositories(aws, name):
    return aws("ecr", "describe-repositories", "--repository-names", name,
               missing="RepositoryNotFoundException")


PORTS = dict(zip(SERVICES, (8082, 8084, 8086, 8081)))


def ensure_execution_role(aws):
    """O ECS exige um papel de execução na tarefa Fargate que usa imagem do ECR."""
    role = aws("iam", "get-role", "--role-name", EXECUTION_ROLE, missing="NoSuchEntity")
    if role is None:
        role = aws("iam", "create-role", "--role-name", EXECUTION_ROLE,
                   "--assume-role-policy-document", json.dumps(ECS_TASKS_TRUST))
    if role["Role"]["Arn"] != EXECUTION_ROLE_ARN:
        raise RuntimeError(f"Papel inesperado: {role['Role']['Arn']}")
    aws("iam", "attach-role-policy", "--role-name", EXECUTION_ROLE, "--policy-arn", EXECUTION_POLICY)
    print("IAM OK", EXECUTION_ROLE_ARN, flush=True)


def register_task(aws, service, repository_uri):
    """Register a local ECS blueprint only when our managed fields change."""
    family = "olx-" + service
    port = PORTS[service]
    container = {"name": service, "image": repository_uri + ":lab", "essential": True,
                 "environment": [{"name": "PORT", "value": str(port)}],
                 "portMappings": [{"containerPort": port, "protocol": "tcp"}]}
    spec = {"family": family, "cpu": "256", "memory": "512", "networkMode": "awsvpc",
            "requiresCompatibilities": ["FARGATE"], "executionRoleArn": EXECUTION_ROLE_ARN,
            "containerDefinitions": [container]}
    def matches(task):
        containers = task.get("containerDefinitions", [])
        if len(containers) != 1 or any(task.get(k) != v for k, v in spec.items() if k != "containerDefinitions"):
            return False
        c = containers[0]
        return (all(c.get(k) == container[k] for k in ("name", "image", "essential", "environment"))
                and [(m.get("containerPort"), m.get("protocol")) for m in c.get("portMappings", [])]
                == [(port, "tcp")])
    versions = aws("ecs", "list-task-definitions", "--family-prefix", family, "--sort", "DESC")
    exact = next((arn for arn in versions["taskDefinitionArns"]
                  if arn.split("/")[-1].split(":")[0] == family), None)
    if exact is None or not matches(aws("ecs", "describe-task-definition",
                                        "--task-definition", exact)["taskDefinition"]):
        exact = aws("ecs", "register-task-definition", "--cli-input-json",
                    json.dumps(spec))["taskDefinition"]["taskDefinitionArn"]
    if not matches(aws("ecs", "describe-task-definition", "--task-definition", exact)["taskDefinition"]):
        raise RuntimeError(f"Definição ECS divergente: {family}")
    print("ECS OK", exact, flush=True)


def provision(aws):
    ensure_execution_role(aws)
    for service in SERVICES:
        name = f"olx/{service}"
        if repositories(aws, name) is None:
            aws("ecr", "create-repository", "--repository-name", name)
        result = repositories(aws, name)
        if not result or not any(row["repositoryName"] == name for row in result["repositories"]):
            raise RuntimeError(f"ECR sem confirmação: {name}")
        print("ECR OK", name, flush=True)
        register_task(aws, service, result["repositories"][0]["repositoryUri"])

    existing = aws("s3api", "list-buckets")["Buckets"]
    if not any(row["Name"] == BUCKET for row in existing):
        aws("s3api", "create-bucket", "--bucket", BUCKET)
    aws("s3api", "head-bucket", "--bucket", BUCKET)
    print("S3 OK", BUCKET, flush=True)


def snapshot(aws, ad_id):
    port = int(os.environ.get("ADS_HOST_PORT", "8082"))
    with urlopen(f"http://127.0.0.1:{port}/ads/{ad_id}", timeout=5) as res:
        ad = json.load(res)
    if UUID(ad["id"]) != ad_id or ad["status"] != "APPROVED":
        raise RuntimeError("Snapshot requer o mesmo anúncio já aprovado no Ads Command.")
    record = {"schemaVersion": 1, "adId": str(ad_id), "status": ad["status"],
              "category": ad["category"], "createdAt": ad["createdAt"]}
    data = json.dumps(record, sort_keys=True, separators=(",", ":")).encode()
    digest = hashlib.sha256(data).hexdigest()
    key = f"approved/v1/{ad_id}/{digest}.json"
    with tempfile.TemporaryDirectory() as tmp:
        source, target = Path(tmp) / "send.json", Path(tmp) / "read.json"
        source.write_bytes(data)
        address = ["--bucket", BUCKET, "--key", key]
        aws("s3api", "put-object", *address, "--content-type", "application/json", "--body", str(source))
        aws("s3api", "get-object", *address, str(target))
        if target.read_bytes() != data:
            raise RuntimeError("Snapshot lido diverge dos bytes enviados.")
    print(f"Snapshot conferido s3://{BUCKET}/{key}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--snapshot", type=UUID, metavar="AD_ID", help="arquivar e reler um anúncio aprovado")
    args = parser.parse_args()
    aws = client()
    if args.snapshot:
        snapshot(aws, args.snapshot)
    else:
        provision(aws)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError) as exc:
        sys.exit(f"Operação incompleta: {exc}")
