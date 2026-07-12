# ECS AMI Build Pipeline

Jenkins-driven pipeline that builds a golden, **ECS-optimized** AMI for the CLIXX application with Packer, provisions a bastion/test instance for it with Terraform, and runs an AWS Inspector vulnerability scan against the result.

This repo is a refactor of [eayanwale/packer](https://github.com/eayanwale/packer) (specifically the `CLIXX-AMI-BUILD/stackterraform` subtree), adapted to build an AMI suitable for ECS container instances rather than a plain LAMP host. See [Refactor from `packer`](#refactor-from-packer) below for exactly what changed and why.

**Jenkins pipeline:** [Infra_Deployment_Pipelines » Golden_Image_ECS_Pipelines » ECS_Image_Pipeline](http://ec2-35-170-212-209.compute-1.amazonaws.com:8080/job/Infra_Deployment_Pipelines/job/Golden_Image_ECS_Pipelines/job/ECS_Image_Pipeline/)

## Repo layout

```
ECS-AMI-BUILD/
├── images/
│   ├── image.pkr.hcl               # Packer template (ECS-optimized Amazon Linux 2, amazon-ebs builder)
│   ├── ai-source-audit-prompt.txt  # Prompt fed to the Claude Code AI audit stage
│   ├── Jenkinsfile                 # Pipeline definition
│   └── Jenkinsfile-1               # Alternate/backup pipeline definition
├── instances/
│   ├── main.tf                     # Key pair, security group, EC2 instance built from the AMI
│   ├── variables.tf                # Region, VPC, subnets, key path, AMI name
│   ├── inspector.tf                # Enables AWS Inspector2 (EC2 scanning) on the account
│   ├── inspector-agentinstall.tpl  # Inspector agent install script
│   └── ses_key.pub                 # Public key installed on the instance
└── scripts/
    ├── setup.sh                    # Packer provisioner: installs LAMP stack (Apache, MariaDB, PHP)
    └── setup_old.sh                # Previous version of the provisioning script
```

Unlike the source repo, everything here lives at the repo root — there is no `CLIXX-AMI-BUILD/stackterraform/` nesting. See below.

## Refactor from `packer`

This repo started as the `CLIXX-AMI-BUILD/stackterraform` folder of [eayanwale/packer](https://github.com/eayanwale/packer), pulled out into its own repo and adjusted to target ECS. Changes made during the refactor:

1. **Flattened the directory structure.** The source repo nested everything under `CLIXX-AMI-BUILD/stackterraform/{images,instances,scripts}`. Here, `images/`, `instances/`, and `scripts/` sit directly at the repo root. All `cd` paths and `sh` steps in the `Jenkinsfile` were updated to match (e.g. `cd images` instead of `cd CLIXX-AMI-BUILD/stackterraform/images`).
2. **Switched the source AMI to an ECS-optimized image.** `image.pkr.hcl` now filters on `amzn2-ami-ecs-hvm-*-x86_64-ebs` instead of the generic `amzn2-ami-hvm-*-x86_64-gp2`, and the Packer `amazon-ami` data source was renamed from `al2` to `ecs_al2` to reflect that.
3. **Renamed the built AMI** from `ami-stack-5` to `ami-ecs-stack-5` (and the per-build ID from `ami-stack-${BUILD_NUMBER}` to `ami-ecs-stack-${BUILD_NUMBER}`), everywhere the name is referenced: `image.pkr.hcl`, the `sed` substitution in `Jenkinsfile`, `instances/main.tf` (`data.aws_ami.stack` filter), and `instances/variables.tf`.
4. **Increased the root volume** from 10GB to 30GB (`launch_block_device_mappings.volume_size` in `image.pkr.hcl`) to accommodate container images on the ECS host.
5. Provisioning (`scripts/setup.sh`), the Terraform `inspector.tf`, `Jenkinsfile-1`, and the AI audit prompt were carried over unchanged.

### Known follow-up from the refactor

- `Jenkinsfile`'s `archiveArtifacts` step still references the **old nested path** (`CLIXX-AMI-BUILD/stackterraform/instances/inspector-findings.json`) even though the `Build Vulnerability Report` stage now writes the file to `instances/inspector-findings.json`. This wasn't updated along with the other `cd` paths, so artifact archiving for the vulnerability report currently fails silently (`allowEmptyArchive: true`). Fix by pointing it at `instances/inspector-findings.json`.
- The provisioning script (`scripts/setup.sh`) still installs a plain LAMP stack (Apache/MariaDB/PHP) — it has not yet been updated to install/configure Docker or the ECS agent, which is normally expected on an ECS-optimized AMI. The base AMI and volume size were changed for ECS, but the provisioner wasn't.

## Pipeline overview (`Jenkinsfile`)

Triggered manually with an `ACTION` choice parameter:

| Action | What runs |
|---|---|
| `image_build` | AI source audit → Packer AMI build |
| `tf_apply_scan` | AI source audit → Terraform init/plan/apply → Inspector vulnerability report |
| `full` | All of the above: AMI build, infra apply, and vulnerability scan |
| `tf_destroy` | Terraform destroy |

Stages, in order:

1. **AI Source Code Audit** — runs Claude Code (`claude-sonnet-5`) inside the pipeline, driven by `images/ai-source-audit-prompt.txt`, to scan the workspace for hardcoded secrets and auto-fix minor `.tf` syntax issues (via `terraform fmt`/`validate`). Stops without proceeding if secrets are found. If it fixes anything, it commits to a `claude-fix/*` branch, tags it, and opens a PR against `development` via `gh`.
2. **Packer AMI Build** — stamps the AMI name (`ami-ecs-stack-${BUILD_NUMBER}`) and runs `packer build` against `image.pkr.hcl`.
3. **Terraform init / plan** — initializes the `instances` stack (S3 backend) and produces a plan.
4. **Build Instance** — `terraform apply` to launch an EC2 instance from the freshly built AMI.
5. **Build Vulnerability Report** — queries AWS Inspector2 findings for the account, archives them as `inspector-findings.json` (see known follow-up above).
6. **Destroy Instance** — tears down the Terraform-managed infrastructure (`tf_destroy` only).

Slack notifications (`#stackjenkins`) are sent at the start/end of each major stage and on pipeline success/failure.

## Packer image (`images/image.pkr.hcl`)

- Builder: `amazon-ebs`, sourced from the latest ECS-optimized Amazon Linux 2 AMI (`amzn2-ami-ecs-hvm-*-x86_64-ebs`).
- Instance type: `t2.small`, 30GB `gp2` root volume.
- AMI is shared to the account IDs in `aws_accounts` and copied to `us-east-1` (`ami_regions`).
- Provisioning is delegated entirely to `../scripts/setup.sh`.

`setup.sh` installs and enables a LAMP stack (Apache + MariaDB + PHP 7.2 via `amazon-linux-extras`), opens up `AllowOverride All` in the Apache config, tunes TCP keepalive, and sets ownership/permissions on `/var/www` for `ec2-user`/`apache`.

## Terraform (`instances/`)

- Remote state: S3 backend (`enoch-tf-state-bucket`, key `stack-AMI/terraform.tfstate`, `us-east-1`, profile `stackprog-dev`).
- Creates a key pair from `ses_key.pub`, a security group allowing inbound `22`, `80`, `8080` from `0.0.0.0/0`, and a `t2.micro` instance looked up by AMI name (`data.aws_ami.stack`, matching `ami-ecs-stack-5`).
- `inspector.tf` enables AWS Inspector2 EC2 scanning for the current account.

## Prerequisites

- Jenkins with the Packer and Terraform (`terraform-1.10`) tools configured, plus the Claude Code AI Agent plugin.
- Jenkins credentials: `Claude_API` (Anthropic API key), `GITHUB_TOKEN`/`GH_TOKEN` (for the AI audit's PR step), AWS credentials with permissions for EC2, Inspector2, and the Terraform state S3 bucket.
- An existing VPC/subnets in `us-east-1` matching the defaults in `variables.tf` (or override them).
- Slack integration configured for the notifications to work.

## Known gaps / things to double-check before relying on this

- The security group in `main.tf` opens ports 22, 80, and 8080 to `0.0.0.0/0` — tighten `cidr_blocks` for anything beyond a throwaway test instance.
- Several values are hardcoded (AWS account IDs, VPC/subnet IDs, S3 state bucket, IAM instance profile) and assume a specific AWS account/environment.
- `Jenkinsfile-1` is an older pipeline/skeleton — confirm which one is actually wired to the Jenkins job before editing.
- See [Known follow-up from the refactor](#known-follow-up-from-the-refactor) for the stale `archiveArtifacts` path and the LAMP-vs-ECS provisioner mismatch.
