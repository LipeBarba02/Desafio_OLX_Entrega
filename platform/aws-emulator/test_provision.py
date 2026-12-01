"""Contratos offline do provisionador. O servidor AWS não participa destes testes."""
import hashlib
import io
import json
import unittest
from pathlib import Path
from unittest.mock import Mock, patch
from uuid import uuid4

import provision as lab


class InventoryTest(unittest.TestCase):
    def test_repeat_reuses_exact_revision(self):
        versions = {}
        def call(service, operation, *args):
            self.assertEqual(service, "ecs")
            if operation == "list-task-definitions":
                return {"taskDefinitionArns": list(versions)}
            if operation == "register-task-definition":
                arn = f"arn:local/task-definition/olx-ads-service:{len(versions)+1}"
                versions[arn] = dict(json.loads(args[1]), taskDefinitionArn=arn)
                return {"taskDefinition": versions[arn]}
            self.assertEqual(operation, "describe-task-definition")
            return {"taskDefinition": versions[args[1]]}
        for _ in range(2):
            lab.register_task(call, "ads-service", "example/olx/ads-service")
        self.assertEqual(len(versions), 1)

    def test_task_definition_names_the_execution_role(self):
        """O ECS exige papel de execução para tarefa Fargate com imagem do ECR (erro visto no emulador)."""
        sent = []
        def call(service, operation, *args):
            self.assertEqual(service, "ecs")
            if operation == "list-task-definitions":
                return {"taskDefinitionArns": []}
            if operation == "register-task-definition":
                spec = json.loads(args[1])
                sent.append(spec)
                return {"taskDefinition": dict(spec, taskDefinitionArn="arn:local/task-definition/olx-ads-service:1")}
            return {"taskDefinition": dict(sent[-1], taskDefinitionArn=args[1])}
        lab.register_task(call, "ads-service", "example/olx/ads-service")
        self.assertEqual(sent[0]["executionRoleArn"], lab.EXECUTION_ROLE_ARN)

    def test_execution_role_is_created_once_with_the_ecs_tasks_trust(self):
        calls = []
        created = {}
        def call(service, operation, *args, missing=None):
            calls.append((service, operation))
            if operation == "get-role":
                return {"Role": created} if created else None
            if operation == "create-role":
                created.update(RoleName=lab.EXECUTION_ROLE, Arn=lab.EXECUTION_ROLE_ARN)
                trust = json.loads(args[args.index("--assume-role-policy-document") + 1])
                self.assertEqual(trust["Statement"][0]["Principal"], {"Service": "ecs-tasks.amazonaws.com"})
                return {"Role": created}
            self.assertEqual(operation, "attach-role-policy")
            return {}
        for _ in range(2):
            lab.ensure_execution_role(call)
        self.assertEqual(calls.count(("iam", "create-role")), 1)

    def test_pending_never_writes(self):
        ad_id = uuid4()
        data = json.dumps({"id": str(ad_id), "status": "PENDING_MODERATION"}).encode()
        aws = Mock()
        with patch.object(lab, "urlopen", return_value=io.BytesIO(data)), self.assertRaises(RuntimeError):
            lab.snapshot(aws, ad_id)
        aws.assert_not_called()

    def test_approved_round_trip_with_stable_key(self):
        ad_id = uuid4()
        data = dict(id=str(ad_id), status="APPROVED", category="imoveis", createdAt="2026-01-01T00:00:00Z")
        objects = {}
        def call(service, operation, *args):
            key = args[args.index("--key") + 1]
            if operation == "put-object":
                objects[key] = Path(args[-1]).read_bytes()
            else:
                self.assertEqual(operation, "get-object")
                Path(args[-1]).write_bytes(objects[key])
        for _ in range(2):
            with patch.object(lab, "urlopen", return_value=io.BytesIO(json.dumps(data).encode())):
                lab.snapshot(call, ad_id)
        self.assertEqual(len(objects), 1)
        key, value = next(iter(objects.items()))
        self.assertIn(hashlib.sha256(value).hexdigest(), key)
        self.assertEqual(json.loads(value)["adId"], str(ad_id))
