# Docker and infrastructure as code in Pulse

## The concepts

Docker packages application code, Python, and runtime dependencies into an image.
A container is an instance created from an image. The Pulse image serves two
roles through different commands: Gunicorn for `web`, and Flask's monitor command
for `scheduler`. Caddy uses a separate image. SQLite is a database file in a
persistent volume, not another container inside the application image.

Infrastructure as Code (IaC) means describing infrastructure in versioned files
and using a tool to reconcile it with the real environment. Terraform is the
tool; HCL is its configuration language; the AWS provider talks to AWS APIs.
`plan` previews changes, while `apply` executes a reviewed plan. State tracks the
resources Terraform owns. The existing EC2 instance and security group remain
outside Terraform ownership; current Terraform environments reuse that host.

## Practices implemented and remaining

| Practice | Pulse implementation or limitation |
|---|---|
| Small, trusted base | Official `python:3.12-slim`; install runtime dependencies from `requirements.txt`. Small size alone does not establish security. |
| Non-root application | Image `USER appuser`, UID 10001. SSM performs host administration as root; the temporary deployment preflight also runs as root, while web and scheduler run as the application user. |
| Exclude unrelated and private files | `.dockerignore` excludes Git, local databases, environment files and Terraform state from the build context. The Dockerfile copies explicit application paths. |
| Versioned deployment artifacts | ECR immutable tags use the commit SHA; deploy the tested image and verify actual image IDs. Mutable upstream base tags mean rebuilding a commit is not necessarily bit-for-bit identical. |
| Build caching | Copy/install dependency requirements before copying frequently changed application code. |
| Persistent data | Separate named SQLite volumes; retain the existing production volume. Separate S3 backups and verified restore protect against host storage loss. |
| Runtime secrets | Read-only file-mounted session key; values stay outside image layers, Docker environment variables, source and Terraform state. Local Compose file secrets are not a dedicated encrypted secret store on the host. |
| Runtime restrictions | Application containers drop capabilities, disallow new privileges, and have CPU/memory limits and log rotation. |
| Limited ingress | Public HTTPS enters through Caddy; application ports bind to loopback. Dev has no public Caddy service. |
| Test before rollout | Twenty application tests locally and in CI/image; separate CI-secret check; deploy/check dev before choosing prod. Promotion is an operator decision, not an automatic mandatory gate enforced by the workflow. |
| Health verification | Web/database endpoint and separate scheduler freshness endpoint, plus a fresh completed round after deployment. These are not complete functional tests of monitored external websites. |
| Base/dependency maintenance | Review and update dependencies and base images. Automated image vulnerability scanning and digest-pinned base images remain follow-up work. |
| Multi-stage builds | Useful when build tools/artifacts can be excluded from runtime. The current small Python application has a single-stage build; do not claim multi-stage experience from this project yet. |

## What can be demonstrated

- Build a versioned image in CI, test it, and publish it to ECR.
- Deploy the same image to the test copy and the public copy through OIDC/SSM.
- Inspect the different Compose projects and volumes.
- Restart the dev web container and validate an earlier signed session.
- Show separate Terraform state keys and a no-change plan for each root.
- Show secret names, access policies and successful injection checks without
  revealing secret values.

These exercises demonstrate a small single-host deployment, not high availability,
separate-account isolation, automatic secret rotation or zero-downtime rollout.

## References

- [Docker build best practices](https://docs.docker.com/build/building/best-practices/)
- [Docker build secrets](https://docs.docker.com/build/building/secrets/)
- [Terraform S3 backend and locking](https://developer.hashicorp.com/terraform/language/backend/s3)
- [GitHub Actions secrets](https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/use-secrets)
