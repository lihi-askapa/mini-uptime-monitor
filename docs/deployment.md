# Controlled deployment to EC2

The manually triggered **Deploy Pulse to EC2** workflow publishes nothing itself:
it deploys a previously tested ECR image. See [environments and secrets](environments-and-secrets.md)
for the Terraform roots, runtime boundaries and secret handling.

## Select and deploy an image

1. Wait for successful **Test, build and publish image** CI on `main`. It runs
   20 application tests, verifies the separate CI session secret, builds amd64,
   runs the 20 tests in the image and publishes the commit-SHA tag to ECR.
2. Open **Actions → Deploy Pulse to EC2 → Run workflow** on branch `main`.
3. Choose `dev` first (the default) and enter the full 40-character commit SHA.
   Use a version supporting `SECRET_KEY_FILE`, such as the verified
   `2dfca13a6852d014ed65c8c1bb3308b6f510da06`.
4. Wait for green and inspect the summary/SSM output. Use the SSH tunnel described
   in the guide to view dev, which has only loopback ingress.
5. Choose `prod` explicitly and deploy the **same image SHA** after checking dev.
6. Verify public page behavior as well as health. CI success and health endpoints
   do not establish every UI or external target feature works.

```bash
gh workflow run deploy.yml --repo lihi-askapa/mini-uptime-monitor --ref main -f environment=dev -f image_tag=2dfca13a6852d014ed65c8c1bb3308b6f510da06
```

Use `environment=prod` only when deliberately updating the public copy. The
workflow validates a successful main-branch publishing CI run for the SHA, but
it does not automatically require a previous dev deployment or reviewer approval.

## What executes

GitHub Environment branch policies allow `main`. OIDC obtains the corresponding
`pulse-dev-github-deployer` or `pulse-prod-github-deployer` role. Each role can
invoke its one environment-specific SSM document on the fixed project instance
and read command results. The documents are **pinned to version 1** in the workflow:
`pulse-dev-deploy` and `pulse-prod-deploy`. Changing a document requires reviewing
and updating its pinned workflow version, not silently deploying a mutable default.

The document embeds the reviewed module script and generated Compose configuration.
The script retrieves the environment session key using the EC2 instance role,
checks image support before replacing services, installs a restricted key file,
updates that environment's Compose project and verifies exact image IDs and a
new scheduled round. Production also checks public HTTPS. Values are never passed
as SSM parameters, image layers or Docker environment variables.

GitHub serializes deployment runs and the host serializes both environments with
backup operations through a shared lock. GitHub polls command results for up to
20 minutes; the SSM script limit is 15 minutes. Cancelling GitHub does not prove
that an already accepted SSM command stopped. Inspect SSM before retrying.

## Recovery and operational boundaries

- Previous/current image references live under `/var/lib/pulse/<environment>`.
- There is no automatic rollback. Choose and verify a compatible earlier image
  through the same environment workflow. Schema-migration recovery is untested.
- Preflight rejects old images that ignore `SECRET_KEY_FILE`. The original
  `mini-uptime-monitor-deploy` document, its original role, old three-file Compose
  configuration and earlier recovery records remain available for a deliberate
  legacy recovery procedure. They are not used by the current workflow.
- The current server configuration is `compose.environment.yaml`; production
  retains its project name, public hostname and existing named data/Caddy volumes.
- Dev has its own volume and loopback port, but shares the host and instance role.
  A host failure or resource exhaustion can affect both environments.
- Runtime key rotation is deliberate, not automated; rotating the Flask key
  invalidates existing session cookies and visitors need to reload.

## Verified evidence

Image `2dfca13a6852d014ed65c8c1bb3308b6f510da06` passed publishing CI
[46191363079](https://github.com/lihi-askapa/mini-uptime-monitor/actions/runs/46191363079),
then deployed successfully to dev in
[46191444180](https://github.com/lihi-askapa/mini-uptime-monitor/actions/runs/46191444180)
and prod in
[46191547521](https://github.com/lihi-askapa/mini-uptime-monitor/actions/runs/46191547521).
Mounted keys, distinct volumes and health were verified on the host. An actual
dev web-container restart retained a signed session without restarting prod web.

Earlier compatible-image upgrade/rollback exercises succeeded in runs 46098753552
and 46098856078 using the legacy workflow. They did not test a schema rollback.
