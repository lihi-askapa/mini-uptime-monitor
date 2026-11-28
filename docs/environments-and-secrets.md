# Environments and secrets

## What the two environments mean

`prod` serves the public Pulse website. `dev` is an on-demand pre-release test
copy on the **same EC2 host**, not a second server or a separate AWS account.
In this project it serves a staging-like purpose: deploy and check the complete
application before choosing to update the public copy. Local Mac development and
GitHub's temporary CI runner remain separate from this server test copy.

| Property | dev | prod |
|---|---|---|
| Terraform root | `infra/terraform/environments/dev` | `infra/terraform` (also owns shared account resources) |
| Reviewed variable file | `dev.tfvars` | `prod.tfvars` |
| S3 state key | `pulse/environments/dev/terraform.tfstate` | `pulse/terraform.tfstate` (existing state retained) |
| Compose project | `pulse-dev` | `mini-uptime-monitor` (existing name retained) |
| Host port | `127.0.0.1:8082` | `127.0.0.1:8081`, behind public Caddy HTTPS |
| SQLite volume | `pulse-dev_monitor-data` | `mini-uptime-monitor_monitor-data` (existing volume retained) |
| AWS secret name | `pulse/dev/session-key` | `pulse/prod/session-key` |
| SSM deployment document | `pulse-dev-deploy`, version 1 | `pulse-prod-deploy`, version 1 |
| GitHub deployment role | `pulse-dev-github-deployer` | `pulse-prod-github-deployer` |
| Restart policy | No automatic restart | Unless stopped |

The shared `modules/environment` module defines each environment's secret
metadata, non-secret SSM configuration, bounded deployment document and GitHub
OIDC deployment role. It does not create another EC2 instance, copy production
SQLite data, or duplicate the shared ECR registry and OIDC identity provider.

Each root validates its environment name: the production root rejects `dev`, and
the development root rejects `prod`. Separate directories and fixed backend keys
reduce accidental state switching. Sharing a state bucket does not merge states.
Both states retain S3 encryption, versioning and locking.

These are operational boundaries, **not complete security or failure isolation**.
The host, disk, EC2 instance role, AWS account and resource capacity are shared.
An administrator or compromised host can access both environments. Development
load can affect production. The production administrator's AWS credentials can
manage either state. Production backups cover the production volume only.

## Terraform commands

Run from the repository root after authenticating the personal AWS profile:

```bash
AWS_PROFILE=pulse-personal terraform -chdir=infra/terraform init
AWS_PROFILE=pulse-personal terraform -chdir=infra/terraform plan -var-file=prod.tfvars

AWS_PROFILE=pulse-personal terraform -chdir=infra/terraform/environments/dev init
AWS_PROFILE=pulse-personal terraform -chdir=infra/terraform/environments/dev plan -var-file=dev.tfvars
```

Apply only a reviewed plan for the intended root. A `.tfvars` file changes inputs;
it does not create a separate state. The committed files contain only the public
environment name. Never add passwords or session keys to them. Existing resource
addresses and the original production backend key were not moved or replaced.

## What the session key protects

Flask signs its session cookie. Pulse uses that session to retain the random
CSRF form token for public manual checks; this is not a user login system.
Signing detects modification; it does not encrypt cookie contents.

Previously an unspecified key was generated each time the app started. A cookie
from an earlier process could therefore stop validating after deployment. A
stable external key lets compatible app processes validate earlier cookies.
Intentional key rotation invalidates existing cookies and visitors must reload.
No automatic rotation has been configured.

`SECRET_KEY_FILE` tells the app where to read the mounted key. If configured, it
takes priority over `SECRET_KEY`; a missing, unreadable, empty or short file fails
startup rather than silently selecting another key. Local runs without a file
retain the existing environment-variable/random-key fallback.

Terraform creates the **secret container and metadata**, not its value. The
bootstrap helper generates independent cryptographically random values outside
Terraform. There is no `aws_secretsmanager_secret_version` or secret-value data
source: the values must not enter Terraform variables, outputs, plans or state.
Secrets Manager storage/API use can incur charges; no new EC2 host is provisioned.

## How deployment receives a secret

1. Choose `dev` or `prod` in the GitHub deployment workflow and supply a tested
   commit SHA. The default is `dev`; production is an explicit selection.
2. GitHub checks the publishing CI result and obtains short-lived AWS credentials
   through OIDC. Each role trusts only its named GitHub Environment. GitHub
   environment branch policies allow `main` only; no required-reviewer gate is
   configured. Users with appropriate repository permissions can dispatch.
3. The role may invoke only its fixed environment document on the project host.
   It does not have permission to retrieve the session key.
4. The host's instance role retrieves the requested environment's key from
   Secrets Manager. The host role can read both Pulse keys, not arbitrary secrets.
5. The script stages the value in a root-private temporary directory and installs
   a mode-0400 file owned by application UID 10001 under `/var/lib/pulse/<env>`.
   Docker Compose mounts it read-only at `/run/secrets/session_key` in `web`.
   This is a local Compose file mount, not a Swarm secret store. The host copy is
   plaintext with OS permissions on the encrypted EC2 disk; host root can read it.
6. Deployment checks exact image IDs, application/database health, and a new
   scheduler round. Production also checks its public HTTPS endpoints.

The key is not baked into an image, placed in a Docker environment variable,
passed in an SSM parameter or printed to logs. New deployments require an image
that implements `SECRET_KEY_FILE`; preflight rejects older incompatible images
before touching the running services. Roll back only to a compatible version or
use the explicitly reviewed legacy recovery path. There is no automatic rollback.
Both environments and backups serialize through the existing host deployment lock.

## GitHub Actions Secret

`PULSE_CI_SESSION_KEY` is a separate **CI-only repository secret**. It is not
copied from production and is never used to authenticate to AWS. The main-branch
CI workflow injects it as `SECRET_KEY` for `scripts/check_session_secret.py`.
The check signs a session, recreates the application and verifies the earlier
session still validates, using temporary SQLite data. It logs only the result.
The step is skipped for pull requests; the five file-key unit tests run normally.

AWS access continues to use OIDC, not permanent keys in GitHub Secrets.
GitHub Environment settings and the repository secret are configured through the
GitHub API/CLI, not owned by the AWS Terraform provider.

`scripts/bootstrap_secrets.py` is an operator helper: verify the personal account,
initialize missing AWS secret values and the CI-only GitHub secret, and retain
existing values on subsequent runs. It is not a rotation tool. AWS initialization
uses a mode-0600 local temporary JSON file, automatically deleted after the API
request; GitHub receives its CI key through CLI stdin. No values appear in shell
arguments. Never run helpers
with debug output that could expose credentials or request payloads.

## Viewing and stopping the test copy

Dev binds to loopback only. Do not open port 8082 in the security group.
For a local preview, use the existing restricted SSH access:

```bash
ssh -i ~/.ssh/mini-uptime-monitor-key.pem -L 8082:127.0.0.1:8082 ec2-user@13.60.191.46
```

Open `http://127.0.0.1:8082` on the Mac. Dev disables public-demo form protection
because it has no public ingress; do not expose this configuration to the Internet.

To stop the test containers on the server, without deleting their data:

```bash
sudo docker stop pulse-dev-scheduler-1 pulse-dev-web-1
```

Use the Dev deployment workflow to start them again. Do not use `down -v` on the
production project. New production deployments use `compose.environment.yaml`;
the earlier Compose files remain for local use and documented legacy recovery.

## Tests and verification

The application suite now has 20 tests, including five new file-key checks:

- Signed session survives application recreation with the same mounted key.
- File key takes precedence over an environment-variable key.
- Missing configured file does not silently fall back to another key.
- Empty key is rejected.
- Short key is rejected without including it in the error message.

Verified on 2026-11-28:

- [CI 46191363079](https://github.com/lihi-askapa/mini-uptime-monitor/actions/runs/46191363079): 20 tests, CI secret injection, image build and 20 container tests passed.
- [Dev deployment 46191444180](https://github.com/lihi-askapa/mini-uptime-monitor/actions/runs/46191444180) and [prod deployment 46191547521](https://github.com/lihi-askapa/mini-uptime-monitor/actions/runs/46191547521): same image `2dfca13a6852d014ed65c8c1bb3308b6f510da06`.
- A signed probe session survived an actual dev web-container restart. Production
  web was not restarted by that exercise.
- Host checks confirmed separate volumes, different mounted keys, both health
  endpoints for both environments and public production HTTPS. Production's
  existing history remained (9,530 rows at verification; dev had nine).
- Both Terraform plans reported no changes. All 24 pre-existing resource IDs
  were retained; prod/shared now has 30 resources and dev has five.
- Bootstrap was rerun and retained existing AWS and GitHub secrets.

These results do not establish high availability, automatic secret rotation or
mandatory dev-to-prod promotion enforcement. See the context for SSM command IDs.

Deployment example (replace the tag with a successfully published compatible SHA):

```bash
gh workflow run deploy.yml --repo lihi-askapa/mini-uptime-monitor --ref main -f environment=dev -f image_tag=2dfca13a6852d014ed65c8c1bb3308b6f510da06
```

After checking dev, use the same command with `environment=prod` and the same
image tag. This is a manually controlled promotion of the artifact.
