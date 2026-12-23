# Team Runbook: Terraform via GitHub Actions

This runbook is self-contained. It has the full text of every file the project needs (Part 1), so you do not clone or copy anything. Follow it from Part 0 to build a Terraform project that deploys to AWS through GitHub Actions, with approvals and a protected `main`.

Run commands one at a time, or one block at a time, and read the output before moving on. Unless a step says otherwise, run them from the project folder.

## How the pipeline works

| Event | Workflow | What happens |
| :--- | :--- | :--- |
| Pull request to `main` | `Terraform Plan (Pull Request)` | fmt, init, validate, plan. Posts the plan as a PR comment. **Never applies.** |
| Merge / push to `main` | `Deploy Infrastructure with Terraform` | plan, then **apply**. Creates or changes real AWS resources. |
| Manual run | `Terraform Destroy` | Tears everything down. Requires typing `DESTROY`. |

Key point: **merging a PR deploys it.** A merge to `main` runs the plan and, after approval, `terraform apply`. The exception is a merge that changes only Markdown files (`*.md`) or `.github/CODEOWNERS`: those don't trigger the deploy workflow at all. If a merge mixes docs with any other file, it deploys as usual. You can still run the deploy by hand from the Actions tab (`gh workflow run "Deploy Infrastructure with Terraform" --ref main`).

The PR plan check always runs, even for docs-only PRs, because `main` requires it.

## One-time setup (repo admin)

Use this section when you start a **new project**: a new folder with its own GitHub repo and its own AWS role. Do the parts in order. Each part says where to run it and how to check it worked.

### Before you start: tools and sign-ins (do this once per computer and AWS account)

Do this section even if you think everything is installed. Each check prints a result, so you find a problem here and not halfway through Part 2. **Where:** terminal, except B1, which is the AWS Console.

**A. Install the tools.** You need `git`, `gh` (GitHub CLI), `terraform` (version 1.15 or newer), `aws` (AWS CLI v2) and `python3`. On a Mac with Homebrew:

```bash
brew install git gh awscli python3
brew tap hashicorp/tap && brew install hashicorp/tap/terraform
```

On Linux or Windows, install each from its official download page or your package manager. Then check them:

```bash
git --version
gh --version | head -1
terraform version | head -1
aws --version
python3 --version
```

**You should see:** one version line per tool, and `Terraform v1.15` or higher. If a line says `command not found`, install that tool. If Terraform is older than 1.15, upgrade it, because `main.tf` requires `>= 1.15`.

**B. Sign in to AWS.** The commands in Part 2 need an AWS identity that can create IAM roles, IAM OIDC providers, IAM policies and S3 buckets. The simplest is an IAM user with the **AdministratorAccess** policy. **Do not use the root user's access keys.** On a brand-new account, you only have the root login at first, so create an admin user once:

1. **Where: AWS Console.** Sign in as the root user. Open **IAM**, then **Users**, then **Create user**. Name it (for example `terraform-admin`). On the permissions page choose **Attach policies directly**, tick **AdministratorAccess**, and finish creating the user.
2. Open the new user, then the **Security credentials** tab, then **Create access key**. Choose **Command Line Interface (CLI)**, tick the confirmation box, and create it. Copy both values (the Access key ID and the Secret access key). You can't see the secret again later.
3. **Where: terminal.** Give the AWS CLI the keys:

   ```bash
   aws configure
   ```

   It asks four questions: the Access key ID, the Secret access key, a default region (for example `us-east-1`) and an output format (press Enter for the default). If your organization uses IAM Identity Center (SSO), run `aws configure sso` and then `aws sso login` instead.
4. Check who you are signed in as:

   ```bash
   aws sts get-caller-identity
   ```

**You should see:** JSON with a 12-digit `Account` and an `Arn` ending in `user/<your user name>` (or an assumed role). **If the Arn ends in `:root`,** stop and use the admin user instead. **If not:** `Unable to locate credentials` means `aws configure` wasn't completed. `InvalidClientTokenId` means the access key was typed wrong, so run `aws configure` again.

**C. Sign in to GitHub.** **Where: terminal.**

```bash
gh auth login
gh auth refresh -h github.com -s workflow
gh auth status
```

Choose **GitHub.com**, then **HTTPS**, then **Login with a web browser**, and approve in the browser. The second command adds the `workflow` permission. Without it, GitHub rejects a push that contains files under `.github/workflows/`.

**You should see:** `Logged in to github.com account <you>`, and a token scopes line that includes `repo` and `workflow`.

**D. Tell git who you are.** The first commit in Part 4 fails with "Author identity unknown" without this. **Where: terminal.**

```bash
git config --global user.name
git config --global user.email
```

**You should see:** your name on the first line and your email on the second. If either is empty, set it:

```bash
git config --global user.name "Your Name"
git config --global user.email "you@example.com"
```

**E. A GitHub account that will own the repo,** with admin rights on it. This is your own user, or an organization where you are an owner.

### Part 0: Set your variables

Set these once in the terminal you will use for the whole setup. They are used by every command below. **If you close the terminal, set them again.** Replace the three example values:

```bash
export OWNER=Twolliston-CPG                       # your GitHub user or org
export REPO=my-new-terraform-repo                 # name for the new GitHub repo (also the folder name)
export BUCKET=terraformdatafilesdec01tw           # S3 bucket that holds Terraform state
export AWS_REGION=us-east-1
export AWS_DEFAULT_REGION="$AWS_REGION"
export ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
echo "Account: $ACCOUNT_ID  Repo: $OWNER/$REPO  Bucket: $BUCKET  Region: $AWS_REGION"
```

Check: the last line prints a 12-digit account number. If `aws` prints an error, go back to **B** in "Before you start" and fix your AWS sign-in first.

**`BUCKET` must be a name no one else in the world uses.** S3 bucket names are global across all AWS accounts, so the example above belongs to someone else's account and will fail on yours with `BucketAlreadyExists`. On a **new account**, use a name built from your account ID, which is unique to you:

```bash
export BUCKET=tfstate-$ACCOUNT_ID
echo "Bucket: $BUCKET"
```

Do this right after the block above, in the same terminal. On an account that already has a state bucket you want to keep using, set `BUCKET` to that bucket's name instead. Step 2.0 tells you whether it exists.

### Part 1: Create the project folder, its files and the GitHub repo

Nothing is cloned or copied from another folder. This part writes every file from the text below, with your Part 0 variables filled in. Run each block in the same terminal and in order. Each `cat > file <<'EOF' ... EOF` block is **one command**: paste it whole, from the `cat` line to the closing `EOF` line.

**1.1 Create the folder and start a git repo:**

```bash
mkdir -p ~/projects/TheoWAF/"$REPO"
cd ~/projects/TheoWAF/"$REPO"
git init -b main
mkdir -p .github/workflows scripts
pwd
```

Check: `pwd` prints `.../projects/TheoWAF/<REPO>`. Stay in this folder for the rest of the runbook.

**1.2 Create `main.tf` (the Terraform code).** This one block is not quoted, so the shell fills in your `BUCKET`, `REPO` and `AWS_REGION` from Part 0. The `key` is `master/<REPO>/state`, which is unique to this repo, so two repos never share a state file. It creates one VPC named `tf-actions-vpc` as a harmless thing to deploy:

```bash
cat > main.tf <<EOF
terraform {
  required_version = ">= 1.15"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "s3" {
    bucket       = "${BUCKET}"
    key          = "master/${REPO}/state"
    region       = "${AWS_REGION}"
    use_lockfile = true
    encrypt      = true
  }
}

# Configure the AWS Provider
provider "aws" {
  region = "${AWS_REGION}"
}

# Create a VPC
resource "aws_vpc" "example" {
  cidr_block = "10.0.0.0/16"

  tags = {
    "Name" = "tf-actions-vpc"
  }
}
EOF
```

Check: `grep -A5 'backend "s3"' main.tf` prints your real bucket, `master/<REPO>/state` and your region. If it still shows `${BUCKET}` or empty values, the Part 0 variables weren't set. Set them, and rerun this block.

**1.3 Create the three workflow files** in `.github/workflows/`.

*Pull request plan check (`terraform-plan.yml`).* Runs on every pull request to `main`. It runs fmt, init, validate and plan, then posts the plan as a comment. It never applies:

```bash
cat > .github/workflows/terraform-plan.yml <<'EOF'
name: Terraform Plan (Pull Request)

on:
  pull_request:
    branches:
      - main

permissions:
  contents: read
  id-token: write
  pull-requests: write

concurrency:
  group: terraform-plan-${{ github.event.pull_request.number }}
  cancel-in-progress: true

jobs:
  plan:
    name: Terraform Plan
    runs-on: ubuntu-24.04

    steps:
      - name: Checkout
        uses: actions/checkout@v7

      - name: Configure AWS Credentials
        uses: aws-actions/configure-aws-credentials@v6.3.3
        with:
          role-to-assume: ${{ secrets.AWS_ROLE_ARN }}
          aws-region: us-east-1

      - name: Setup Terraform
        uses: hashicorp/setup-terraform@v4
        with:
          terraform_version: latest

      - name: Terraform Format Check
        id: fmt
        run: terraform fmt -check -recursive

      - name: Terraform Init
        id: init
        run: terraform init -input=false

      - name: Terraform Validate
        id: validate
        run: terraform validate -no-color

      # Plan only. Nothing is applied from a pull request.
      - name: Terraform Plan
        id: plan
        run: terraform plan -input=false -no-color -lock=false 2>&1 | tee plan.txt

      - name: Comment Plan on PR
        if: always() && steps.plan.outcome != 'skipped'
        uses: actions/github-script@v7
        env:
          FMT: ${{ steps.fmt.outcome }}
          INIT: ${{ steps.init.outcome }}
          VALIDATE: ${{ steps.validate.outcome }}
          PLAN: ${{ steps.plan.outcome }}
        with:
          script: |
            const fs = require('fs');
            let plan = fs.existsSync('plan.txt') ? fs.readFileSync('plan.txt', 'utf8') : 'No plan output.';
            const max = 60000;
            if (plan.length > max) plan = plan.slice(0, max) + '\n... (truncated, see workflow logs)';
            const marker = '<!-- terraform-plan-comment -->';
            const body = `${marker}
            ### Terraform Plan
            | Format | Init | Validate | Plan |
            | :-: | :-: | :-: | :-: |
            | ${process.env.FMT} | ${process.env.INIT} | ${process.env.VALIDATE} | ${process.env.PLAN} |

            <details><summary>Show plan</summary>

            \`\`\`
            ${plan}
            \`\`\`
            </details>

            *Plan only. Merging to \`main\` triggers the apply workflow.*`;
            const { owner, repo } = context.repo;
            const issue_number = context.issue.number;
            const comments = await github.paginate(github.rest.issues.listComments, { owner, repo, issue_number });
            const existing = comments.find(c => c.body && c.body.includes(marker));
            if (existing) {
              await github.rest.issues.updateComment({ owner, repo, comment_id: existing.id, body });
            } else {
              await github.rest.issues.createComment({ owner, repo, issue_number, body });
            }

      - name: Fail if plan failed
        if: steps.plan.outcome == 'failure'
        run: exit 1
EOF
```

*Deploy (`terraform-apply.yml`).* Runs when something is merged to `main` (except docs-only changes) or when you start it by hand. It plans, then **waits for your approval** (the `production` environment) before it applies:

```bash
cat > .github/workflows/terraform-apply.yml <<'EOF'
name: Deploy Infrastructure with Terraform 

on:
  push:
    branches:
      - main
    # Docs-only merges don't change infrastructure, so don't plan or apply.
    paths-ignore:
      - '**.md'
      - '.github/CODEOWNERS'
  workflow_dispatch:

permissions:
  contents: read
  id-token: write

jobs:
  plan:
    name: Terraform Plan
    runs-on: ubuntu-24.04

    steps:
      - name: Checkout
        uses: actions/checkout@v7

      - name: Configure AWS Credentials
        uses: aws-actions/configure-aws-credentials@v6.3.3
        with:
          role-to-assume: ${{ secrets.AWS_ROLE_ARN }}
          aws-region: us-east-1

      - name: Setup Terraform
        uses: hashicorp/setup-terraform@v4
        with:
          terraform_version: latest

      - name: Terraform Format Check
        run: terraform fmt -check -recursive

      - name: Terraform Init
        run: terraform init -input=false

      - name: Terraform Validate
        run: terraform validate

      - name: Terraform Plan
        run: terraform plan -input=false -no-color -out=tfplan

      - name: Upload Plan
        uses: actions/upload-artifact@v7
        with:
          name: terraform-plan
          path: |
            tfplan
            .terraform.lock.hcl
          retention-days: 1

  apply:
    name: Terraform Apply
    runs-on: ubuntu-24.04
    needs: plan
    environment: production

    steps:
      - name: Checkout
        uses: actions/checkout@v7

      - name: Configure AWS Credentials
        uses: aws-actions/configure-aws-credentials@v6.3.3
        with:
          role-to-assume: ${{ secrets.AWS_ROLE_ARN }}
          aws-region: us-east-1

      - name: Setup Terraform
        uses: hashicorp/setup-terraform@v4
        with:
          terraform_version: latest

      - name: Download Plan
        uses: actions/download-artifact@v7
        with:
          name: terraform-plan
          path: .

      - name: Terraform Init
        run: terraform init -input=false

      - name: Terraform Apply
        run: terraform apply -input=false -no-color tfplan
EOF
```

*Destroy (`terraform-destroy.yml`).* Runs only by hand. It needs you to type `DESTROY`, and it also waits for approval:

```bash
cat > .github/workflows/terraform-destroy.yml <<'EOF'
name: Terraform Destroy

on:
  workflow_dispatch:
    inputs:
      confirm:
        description: 'Type DESTROY to confirm infrastructure teardown'
        required: true
        type: string

permissions:
  contents: read
  id-token: write

jobs:
  destroy:
    name: Terraform Destroy
    runs-on: ubuntu-24.04
    environment: production

    steps:
      - name: Verify Confirmation
        if: ${{ inputs.confirm != 'DESTROY' }}
        run: |
          echo "Confirmation failed. You must type DESTROY to proceed."
          exit 1

      - name: Checkout
        uses: actions/checkout@v7

      - name: Configure AWS Credentials
        uses: aws-actions/configure-aws-credentials@v6.3.3
        with:
          role-to-assume: ${{ secrets.AWS_ROLE_ARN }}
          aws-region: us-east-1

      - name: Setup Terraform
        uses: hashicorp/setup-terraform@v4
        with:
          terraform_version: latest

      - name: Terraform Init
        run: terraform init -input=false

      - name: Terraform Destroy
        run: terraform destroy -input=false -no-color -auto-approve
EOF
```

These files use `us-east-1`. If your `AWS_REGION` is different, change it in all three with this command (it keeps a `.bak` copy of each, which the second line removes):

```bash
sed -i.bak "s/aws-region: us-east-1/aws-region: $AWS_REGION/" .github/workflows/*.yml
rm -f .github/workflows/*.bak
```

**1.4 Create `CODEOWNERS` and `.gitignore`.** `CODEOWNERS` is not quoted, so it uses your `OWNER`. It names who is asked to review pull requests. `.gitignore` keeps state files, keys and other secrets out of git:

```bash
cat > .github/CODEOWNERS <<EOF
# Code owners are automatically requested for review on pull requests.
# Add teammates or a team (e.g. @your-org/platform-team) to the lines below.
# Enable "Require review from Code Owners" in the branch protection rule for main.

# Default owner for everything
*                   @${OWNER}

# Infrastructure code
*.tf                @${OWNER}

# Pipelines: changes here control what gets deployed or destroyed
/.github/           @${OWNER}
EOF
```

```bash
cat > .gitignore <<'EOF'
# Local .terraform directories
**/.terraform/*


# .tfstate files
*.tfstate
*.tfstate.*

# Crash log files
crash.log
crash.*.log

# Exclude all .tfvars files, which are likely to contain sensitive data, such as
# passwords, private keys, and other secrets. These should not be part of version
# control as they are data points which are potentially sensitive and subject
# to change depending on the environment.
*.tfvars
*.tfvars.json

# Ignore override files as they are usually used to override resources locally and so
# are not checked in
override.tf
override.tf.json
*_override.tf
*_override.tf.json

# Ignore transient lock info files created by terraform apply
.terraform.tfstate.lock.info

# Include override files you do wish to add to version control using negated pattern
# !example_override.tf

# Include tfplan files to ignore the plan output of command: terraform plan -out=tfplan
# example: *tfplan*

# Ignore CLI configuration files
.terraformrc
terraform.rc

# lock files
*.terraform.lock.hcl.*
.terraform.lock.hcl

# Ignore keys
*.json 
!tests/event.json
!tests/output.json
*.pem

#ignore packages
*.rpm
rpm_packages/
*.zip

venv/
EOF
```

**1.5 Create the AWS setup script** (`scripts/setup-aws-role.sh`). Part 2 uses it to create the AWS role, and it can be rerun safely. The quoted marker here is `SCRIPT_EOF`, because the script contains its own `EOF` lines:

```bash
cat > scripts/setup-aws-role.sh <<'SCRIPT_EOF'
#!/usr/bin/env bash
#
# Creates (or updates) the AWS IAM role that one GitHub repo's workflows use
# to deploy Terraform through OIDC. Safe to run more than once.
#
# What it does:
#   1. Checks your tools and sign-ins (aws, gh).
#   2. Creates the GitHub OIDC provider in the AWS account if it is missing.
#   3. Creates the shared guardrail policy "terraform-pipeline-iam" if missing.
#   4. Creates the role "role-for-repo-<REPO>" (or updates its trust policy)
#      so that only this repo's GitHub Actions runs can assume it.
#   5. Attaches PowerUserAccess and terraform-pipeline-iam to the role.
#   6. Checks the result with the IAM policy simulator.
#   7. Optionally saves the role ARN as the repo secret AWS_ROLE_ARN.
#
# It does NOT create the GitHub environment, branch protection or the state
# bucket. See runbook.md (Parts 2.2, 3 and 5) for those.
#
# Usage:
#   scripts/setup-aws-role.sh --owner <OWNER> --repo <REPO> [--set-secret] [--dry-run]
#
# Examples:
#   scripts/setup-aws-role.sh --owner Twolliston-CPG --repo my-new-repo --dry-run
#   scripts/setup-aws-role.sh --owner Twolliston-CPG --repo my-new-repo --set-secret

set -euo pipefail

OWNER=""
REPO=""
SET_SECRET=0
DRY_RUN=0

usage() {
  sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --owner) OWNER="${2:-}"; shift 2 ;;
    --repo) REPO="${2:-}"; shift 2 ;;
    --set-secret) SET_SECRET=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage 0 ;;
    *) echo "Unknown option: $1" >&2; usage 1 ;;
  esac
done

if [ -z "$OWNER" ] || [ -z "$REPO" ]; then
  echo "Error: --owner and --repo are required." >&2
  usage 1
fi

POLICY_NAME="terraform-pipeline-iam"
OIDC_HOST="token.actions.githubusercontent.com"
ROLE_NAME="role-for-repo-${REPO}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

step() { printf '\n==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
die()  { printf 'Error: %s\n' "$*" >&2; exit 1; }

# Run a command that changes something. In dry-run mode, only print it.
change() {
  if [ "$DRY_RUN" -eq 1 ]; then
    info "[dry-run] would run: $*"
  else
    "$@"
  fi
}

[ "$DRY_RUN" -eq 1 ] && echo "DRY RUN: nothing will be created or changed."

# ---------------------------------------------------------------- 1. Checks
step "Checking tools and sign-ins"
command -v aws >/dev/null 2>&1 || die "aws CLI not found."
command -v gh  >/dev/null 2>&1 || die "gh (GitHub CLI) not found."

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text 2>/dev/null)" \
  || die "AWS sign-in failed. Check your AWS profile or credentials."
gh auth status >/dev/null 2>&1 || die "gh is not signed in. Run: gh auth login"
gh api "repos/${OWNER}/${REPO}" --jq .id >/dev/null 2>&1 \
  || die "Repo ${OWNER}/${REPO} not found or not visible to gh. Create it first."

[ "${#ROLE_NAME}" -le 64 ] \
  || die "Role name '${ROLE_NAME}' is ${#ROLE_NAME} characters. IAM allows at most 64. Use a shorter repo name."

info "AWS account: ${ACCOUNT_ID}"
info "GitHub repo: ${OWNER}/${REPO}"
info "Role name:   ${ROLE_NAME}"

OIDC_ARN="arn:aws:iam::${ACCOUNT_ID}:oidc-provider/${OIDC_HOST}"
POLICY_ARN="arn:aws:iam::${ACCOUNT_ID}:policy/${POLICY_NAME}"
ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/${ROLE_NAME}"

# ------------------------------------------------- 2. GitHub OIDC provider
step "GitHub OIDC provider"
if aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$OIDC_ARN" >/dev/null 2>&1; then
  info "Already exists."
else
  info "Missing. Creating it."
  change aws iam create-open-id-connect-provider \
    --url "https://${OIDC_HOST}" --client-id-list sts.amazonaws.com >/dev/null
fi

# ------------------------------------------- 3. Shared guardrail policy
step "Shared guardrail policy (${POLICY_NAME})"
if aws iam get-policy --policy-arn "$POLICY_ARN" >/dev/null 2>&1; then
  info "Already exists. Leaving it unchanged (it is shared by every pipeline role)."
else
  info "Missing. Creating it."
  cat > "${TMP_DIR}/policy.json" <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "AllowIamForTerraformManagedResources",
      "Effect": "Allow",
      "Action": "iam:*",
      "Resource": "*"
    },
    {
      "Sid": "ProtectPipelineRoles",
      "Effect": "Deny",
      "Action": "iam:*",
      "Resource": "arn:aws:iam::${ACCOUNT_ID}:role/role-for-repo-*"
    },
    {
      "Sid": "ProtectGitHubOidcProvider",
      "Effect": "Deny",
      "Action": [
        "iam:DeleteOpenIDConnectProvider",
        "iam:UpdateOpenIDConnectProviderThumbprint",
        "iam:AddClientIDToOpenIDConnectProvider",
        "iam:RemoveClientIDFromOpenIDConnectProvider",
        "iam:TagOpenIDConnectProvider",
        "iam:UntagOpenIDConnectProvider"
      ],
      "Resource": "${OIDC_ARN}"
    },
    {
      "Sid": "ProtectThisPoliciesThemselves",
      "Effect": "Deny",
      "Action": [
        "iam:CreatePolicyVersion",
        "iam:DeletePolicy",
        "iam:DeletePolicyVersion",
        "iam:SetDefaultPolicyVersion"
      ],
      "Resource": "arn:aws:iam::${ACCOUNT_ID}:policy/terraform-pipeline-*"
    }
  ]
}
EOF
  change aws iam create-policy --policy-name "$POLICY_NAME" \
    --policy-document "file://${TMP_DIR}/policy.json" >/dev/null
fi

# ----------------------------------------------------- 4. Role + trust policy
step "Role ${ROLE_NAME}"
# GitHub may send repo IDs in the token subject, so ask GitHub for the exact prefix.
SUB_PREFIX="$(gh api "repos/${OWNER}/${REPO}/actions/oidc/customization/sub" --jq .sub_claim_prefix 2>/dev/null || true)"
if [ -z "$SUB_PREFIX" ]; then
  SUB_PREFIX="repo:${OWNER}/${REPO}"
  info "GitHub returned no subject prefix. Using the plain form: ${SUB_PREFIX}"
fi
info "Trusted subject: ${SUB_PREFIX}:*"

cat > "${TMP_DIR}/trust.json" <<EOF
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "Federated": "${OIDC_ARN}" },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": { "${OIDC_HOST}:aud": "sts.amazonaws.com" },
      "StringLike":   { "${OIDC_HOST}:sub": "${SUB_PREFIX}:*" }
    }
  }]
}
EOF

if aws iam get-role --role-name "$ROLE_NAME" >/dev/null 2>&1; then
  info "Role exists. Updating its trust policy to match this repo."
  change aws iam update-assume-role-policy --role-name "$ROLE_NAME" \
    --policy-document "file://${TMP_DIR}/trust.json"
else
  info "Creating role."
  change aws iam create-role --role-name "$ROLE_NAME" \
    --assume-role-policy-document "file://${TMP_DIR}/trust.json" >/dev/null
fi

# --------------------------------------------------- 5. Attach the policies
step "Attaching policies"
change aws iam attach-role-policy --role-name "$ROLE_NAME" \
  --policy-arn arn:aws:iam::aws:policy/PowerUserAccess
change aws iam attach-role-policy --role-name "$ROLE_NAME" \
  --policy-arn "$POLICY_ARN"
info "Attached: PowerUserAccess, ${POLICY_NAME}"

if [ "$DRY_RUN" -eq 0 ]; then
  ATTACHED="$(aws iam list-attached-role-policies --role-name "$ROLE_NAME" \
    --query 'AttachedPolicies[].PolicyName' --output text)"
  info "Policies on the role now: ${ATTACHED}"
  case "$ATTACHED" in
    *AdministratorAccess*) echo "WARNING: AdministratorAccess is attached. Detach it:" >&2
      echo "  aws iam detach-role-policy --role-name ${ROLE_NAME} --policy-arn arn:aws:iam::aws:policy/AdministratorAccess" >&2 ;;
  esac

  # ------------------------------------------------------ 6. Simulate checks
  step "Checking permissions with the policy simulator"
  sim() {
    aws iam simulate-principal-policy --policy-source-arn "$ROLE_ARN" \
      --action-names "$1" --resource-arns "$2" \
      --query 'EvaluationResults[0].EvalDecision' --output text
  }
  expect() { # action resource wanted
    got="$(sim "$1" "$2")"
    if [ "$got" = "$3" ]; then
      info "ok    $1 -> $got"
    else
      info "FAIL  $1 -> $got (expected $3)"
      FAILED=1
    fi
  }
  FAILED=0
  expect ec2:CreateVpc '*' allowed
  expect s3:CreateBucket '*' allowed
  expect iam:CreateRole '*' allowed
  expect organizations:CreateAccount '*' implicitDeny
  expect iam:UpdateAssumeRolePolicy "$ROLE_ARN" explicitDeny
  expect iam:DeleteOpenIDConnectProvider "$OIDC_ARN" explicitDeny
  [ "$FAILED" -eq 0 ] || die "One or more permission checks failed. Review the role before using it."
fi

# ------------------------------------------------------- 7. Repo secret
if [ "$SET_SECRET" -eq 1 ]; then
  step "Saving AWS_ROLE_ARN as a secret on ${OWNER}/${REPO}"
  change gh secret set AWS_ROLE_ARN --repo "${OWNER}/${REPO}" --body "$ROLE_ARN"
fi

step "Done"
info "Role ARN: ${ROLE_ARN}"
if [ "$SET_SECRET" -eq 0 ]; then
  info "Save it as a repo secret with:"
  info "  gh secret set AWS_ROLE_ARN --repo ${OWNER}/${REPO} --body ${ROLE_ARN}"
fi
info "Next: create the 'production' environment and protect main (runbook Parts 3 and 5)."
SCRIPT_EOF
```

```bash
chmod +x scripts/setup-aws-role.sh
```

**1.6 Check the files.** All of these should succeed:

```bash
ls -A .github/workflows scripts .github/CODEOWNERS
grep -c "role-to-assume" .github/workflows/terraform-apply.yml
grep -c "environment: production" .github/workflows/terraform-apply.yml .github/workflows/terraform-destroy.yml
bash -n scripts/setup-aws-role.sh && echo "script syntax ok"
terraform fmt -check -recursive && echo "terraform fmt ok"
```

**You should see:** three workflow files (`terraform-apply.yml`, `terraform-destroy.yml`, `terraform-plan.yml`), `CODEOWNERS` and `setup-aws-role.sh` listed, `2` for `role-to-assume`, `1` for each `environment: production`, `script syntax ok` and `terraform fmt ok`.

**If not:** a missing or short file usually means a block was pasted in pieces. Delete that file and paste its whole block again, from the `cat` line to the closing marker.

**1.7 Create the new, empty GitHub repo.** Do not push yet. The AWS and GitHub settings in Parts 2 and 3 must exist first, or the first deploy would fail:

```bash
gh repo create "$OWNER/$REPO" --public --source=. --remote=origin
gh repo set-default "$OWNER/$REPO"
git remote -v
```

Check: `origin` shows `github.com/<OWNER>/<REPO>`.

Use `--private` instead of `--public` if you prefer. Required reviewers on a private repo need a paid GitHub plan (see Part 3.2).

### Part 2: AWS setup

Run these in the same terminal, with the variables from Part 0.

**Where each step happens.** Every step below has a **Where** line:

- **Terminal:** type or paste the commands in your shell. Use one terminal window for all of Part 2, because the variables (`ACCOUNT_ID`, `SUB_PREFIX`, `TRUST_FILE` and so on) only exist in that window.
- **Script:** `scripts/setup-aws-role.sh` does the step for you (see the quick path below).
- **AWS Console:** not used in this Part. If you'd rather click through the AWS Console than run commands, use **Part 2: Alternative Manual AWS setup** (right after step 2.6) instead of this Part.

| Step | Where | Script does it? |
|---|---|---|
| 2.0 Check what already exists | Terminal | Partly (the script checks 2.1 and 2.5 itself) |
| 2.1 OIDC provider | Terminal | Yes |
| 2.2 State bucket | Terminal | **No**, do it yourself |
| 2.3 Subject string | Terminal (asks GitHub) | Yes |
| 2.4 Trust policy file | Terminal (local file only) | Yes |
| 2.5 Permissions policy | Terminal | Yes |
| 2.6 Role and attachments | Terminal | Yes |

**2.0 Check what already exists (do this first).**

**Where:** terminal, talking to AWS. **Script:** not needed. Nothing is created or changed by this step.

Three things in Part 2 are **shared**. You create them once per AWS account, and every later repo reuses them: the GitHub OIDC provider, the state bucket, and the `terraform-pipeline-iam` policy. On your first run they probably don't exist. On a later run they probably do. Don't guess: run this and read the three answers:

```bash
echo "1. GitHub OIDC provider:"
if [ -n "$(aws iam list-open-id-connect-providers --query "OpenIDConnectProviderList[?ends_with(Arn,'/token.actions.githubusercontent.com')].Arn" --output text)" ]; then
  echo "   EXISTS  -> skip 2.1"
else
  echo "   MISSING -> do 2.1"
fi
echo "2. State bucket $BUCKET:"
if aws s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1; then
  echo "   EXISTS  -> skip the create commands in 2.2"
else
  echo "   MISSING -> do 2.2 (if the create later says BucketAlreadyExists, the name belongs to someone else, so pick another)"
fi
echo "3. Policy terraform-pipeline-iam:"
if aws iam get-policy --policy-arn "arn:aws:iam::${ACCOUNT_ID}:policy/terraform-pipeline-iam" >/dev/null 2>&1; then
  echo "   EXISTS  -> skip 2.5"
else
  echo "   MISSING -> do 2.5"
fi
```

**You should see:** each of the three lines ends in `EXISTS` or `MISSING`. For each **MISSING**, do the step it names (2.1, 2.2 or 2.5) when you reach it. For each **EXISTS**, skip it. After you have created anything, run this block again and confirm all three now say `EXISTS` before you go on to 2.3.

**If not:** an `AccessDenied` error means your AWS sign-in can't read IAM or S3, so fix that first (see Part 0). If the bucket line says `MISSING` but the bucket should exist, check that `BUCKET` is spelled right and that you are signed in to the right AWS account.

**Choose your path.** After 2.0 you can either run the script (quick path below) or do 2.1 to 2.6 by hand. **Either way, if the bucket is MISSING you must create it yourself in 2.2, because the script never does.**

**Quick path: use the script.** `scripts/setup-aws-role.sh` does steps 2.1, 2.3, 2.4, 2.5 and 2.6 for you (OIDC provider, shared guardrail policy, role and trust policy, policy attachments), checks the result with the policy simulator, and can save the role ARN as the repo secret. It is safe to run more than once. It does **not** create the state bucket (2.2), the `production` environment, or branch protection. Run it from the project folder (the script was created in 1.5):

```bash
# See what it would do. Nothing is created or changed.
scripts/setup-aws-role.sh --owner "$OWNER" --repo "$REPO" --dry-run

# Do it, and save the role ARN as the AWS_ROLE_ARN secret (this also covers 3.1)
scripts/setup-aws-role.sh --owner "$OWNER" --repo "$REPO" --set-secret
```

Check: it ends with `Done` and prints the role ARN, and every line under "Checking permissions" starts with `ok`. If you use the script, create the bucket first if 2.0 said it was MISSING (that is step 2.2), then skip to Part 3.2. The script creates the OIDC provider and the `terraform-pipeline-iam` policy for you when they are missing, so you don't need 2.1 or 2.5 on this path. The steps below are the same actions done by hand, so you can see what the script does and fix things when it fails.

**2.1 Create the GitHub OIDC provider (once per AWS account).**

**Where:** terminal, talking to AWS. **Script:** does it for you.

This lets GitHub Actions sign in to AWS without stored keys. **Only do this if 2.0 said `MISSING` for the OIDC provider.** If it said `EXISTS`, skip to 2.2. Never make a second one.

```bash
aws iam create-open-id-connect-provider \
  --url https://token.actions.githubusercontent.com \
  --client-id-list sts.amazonaws.com
```

**You should see:** a JSON reply with an `OpenIDConnectProviderArn` ending in `/token.actions.githubusercontent.com`.
**If not:** `EntityAlreadyExists` means it was already there, which is fine. Go on to 2.2.

**2.2 Make sure the state bucket exists.**

**Where:** terminal, talking to AWS. **Script:** does **not** do this, so always do it yourself.

Terraform keeps its state file here. **Only create the bucket if 2.0 said `MISSING` for it.** If it said `EXISTS`, skip to 2.3. To create it (for a region other than `us-east-1`, add `--create-bucket-configuration LocationConstraint=$AWS_REGION`):

```bash
aws s3api create-bucket --bucket "$BUCKET" --region "$AWS_REGION"
aws s3api put-bucket-versioning --bucket "$BUCKET" --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket "$BUCKET" \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
```

**You should see:** `create-bucket` prints a `Location` line, and the other two commands print nothing. Confirm with `aws s3api head-bucket --bucket "$BUCKET"` (no output means it exists and is yours).
**If not:** `BucketAlreadyExists` means someone else owns that name, because bucket names are global. Pick a different `BUCKET`, set it again, and redo Part 1.2's `main.tf` before the first commit. `BucketAlreadyOwnedByYou` means it exists, which is fine.

Bucket names are global, so pick a unique one. `main.tf` already uses your `BUCKET` variable (Part 1.2 wrote it). If you decide on a different bucket name after that, change `BUCKET` here and also change `bucket` in the `backend "s3"` block of `main.tf`, and commit that before the first push.

**2.3 Look up the subject string GitHub will send for this repo.**

**Where:** terminal, talking to GitHub (not AWS). **Script:** does it for you.

The role must trust exactly this value. Newer repos use IDs in it, for example `repo:Twolliston-CPG@331839760/my-repo@1507981337`, so don't type it by hand. Ask GitHub:

```bash
export SUB_PREFIX=$(gh api "repos/$OWNER/$REPO/actions/oidc/customization/sub" --jq .sub_claim_prefix)
echo "$SUB_PREFIX"
```

Check: it prints a line starting with `repo:`. If it prints nothing or an error, make sure Part 1.7 (creating the GitHub repo) finished.

**2.4 Write the trust policy.**

**Where:** terminal only. Use the same terminal window you used for 2.3.
**What it does:** the trust policy says "only GitHub Actions runs from this repo may use the role". You save it to a temporary file now. Step 2.6 hands that file to AWS when it creates the role. Nothing is sent to AWS in this step.
**Why a temporary file:** the repo ignores `*.json` files on purpose, so the file lives outside the repo.

**2.4.1 Check your variables (terminal).** The policy needs two values. Print them:

```bash
echo "ACCOUNT_ID=$ACCOUNT_ID"
echo "SUB_PREFIX=$SUB_PREFIX"
```

**You should see:** a 12-digit account ID, and a `SUB_PREFIX` that starts with `repo:`.
**If not:** a blank value means you opened a new terminal window. Go back and rerun Part 0 for `ACCOUNT_ID` and step 2.3 for `SUB_PREFIX`, then come back here.

**2.4.2 Write the policy file (terminal).** Copy the whole block, from `export` to the last `cat`, and paste it in one go:

```bash
export TRUST_FILE=$(mktemp)
cat > "$TRUST_FILE" <<EOF
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "Federated": "arn:aws:iam::${ACCOUNT_ID}:oidc-provider/token.actions.githubusercontent.com" },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": { "token.actions.githubusercontent.com:aud": "sts.amazonaws.com" },
      "StringLike":   { "token.actions.githubusercontent.com:sub": "${SUB_PREFIX}:*" }
    }
  }]
}
EOF
cat "$TRUST_FILE"
```

**You should see:** the JSON printed back, with your real account ID in the `Federated` line, and your real repo string followed by `:*` in the `sub` line.
**If not:** if you still see the text `${ACCOUNT_ID}` or `${SUB_PREFIX}`, the variables were empty. Redo 2.4.1. Keep the `:*` on the end of the `sub` line. It also covers pull requests and the `production` environment.

**2.4.3 Leave this terminal open.** Step 2.6 uses `$TRUST_FILE`. If you close the window first, rerun 2.4.2.

**Using the script instead?** `scripts/setup-aws-role.sh` writes and uses this file itself, so you can skip 2.4.

**2.5 Create the permissions policy (once per AWS account).**

**Where:** terminal, talking to AWS. **Script:** does it for you.

Every pipeline role gets two policies:

- `PowerUserAccess` (an AWS-managed policy that already exists): create, change and destroy any resource in any service. It excludes IAM, Organizations and account settings.
- `terraform-pipeline-iam` (custom, you create it once): lets Terraform manage IAM, with guardrails. It allows `iam:*`, then explicitly **denies**:
  - any IAM action on roles named `role-for-repo-*`, so a workflow can't edit its own permissions or trust policy
  - changes to or deletion of the GitHub OIDC provider
  - changes to the `terraform-pipeline-*` policies themselves

**Only create it if 2.0 said `MISSING` for the policy.** If it said `EXISTS`, skip to 2.6. This writes the policy to a temporary file, so nothing is added to the repo, and uses your `ACCOUNT_ID`:

```bash
export POLICY_FILE=$(mktemp)
cat > "$POLICY_FILE" <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "AllowIamForTerraformManagedResources",
      "Effect": "Allow",
      "Action": "iam:*",
      "Resource": "*"
    },
    {
      "Sid": "ProtectPipelineRoles",
      "Effect": "Deny",
      "Action": "iam:*",
      "Resource": "arn:aws:iam::${ACCOUNT_ID}:role/role-for-repo-*"
    },
    {
      "Sid": "ProtectGitHubOidcProvider",
      "Effect": "Deny",
      "Action": [
        "iam:DeleteOpenIDConnectProvider",
        "iam:UpdateOpenIDConnectProviderThumbprint",
        "iam:AddClientIDToOpenIDConnectProvider",
        "iam:RemoveClientIDFromOpenIDConnectProvider",
        "iam:TagOpenIDConnectProvider",
        "iam:UntagOpenIDConnectProvider"
      ],
      "Resource": "arn:aws:iam::${ACCOUNT_ID}:oidc-provider/token.actions.githubusercontent.com"
    },
    {
      "Sid": "ProtectThisPoliciesThemselves",
      "Effect": "Deny",
      "Action": [
        "iam:CreatePolicyVersion",
        "iam:DeletePolicy",
        "iam:DeletePolicyVersion",
        "iam:SetDefaultPolicyVersion"
      ],
      "Resource": "arn:aws:iam::${ACCOUNT_ID}:policy/terraform-pipeline-*"
    }
  ]
}
EOF
aws iam create-policy --policy-name terraform-pipeline-iam \
  --policy-document "file://$POLICY_FILE" --query Policy.Arn --output text
```

Check: it prints `arn:aws:iam::<ACCOUNT_ID>:policy/terraform-pipeline-iam`.

The guardrail policy is **shared**. Don't create a second copy for the next repo. Attach this same policy in 2.6. The role-name pattern `role-for-repo-*` is what the deny rule matches, so keep that prefix on every pipeline role. Don't give a role Terraform creates a name that starts with `role-for-repo-`, because Terraform wouldn't be able to manage it.

**2.6 Create the role and attach the policies.**

**Where:** terminal, talking to AWS. This is the step that sends the file from 2.4 to AWS. **Script:** does it for you.

```bash
export ROLE_NAME="role-for-repo-$REPO"
aws iam create-role --role-name "$ROLE_NAME" \
  --assume-role-policy-document "file://$TRUST_FILE"
aws iam attach-role-policy --role-name "$ROLE_NAME" \
  --policy-arn arn:aws:iam::aws:policy/PowerUserAccess
aws iam attach-role-policy --role-name "$ROLE_NAME" \
  --policy-arn "arn:aws:iam::${ACCOUNT_ID}:policy/terraform-pipeline-iam"
export ROLE_ARN=$(aws iam get-role --role-name "$ROLE_NAME" --query Role.Arn --output text)
echo "$ROLE_ARN"
```

Check: the last line prints `arn:aws:iam::<ACCOUNT_ID>:role/role-for-repo-<REPO>`. Role names can be at most 64 characters, so shorten `REPO` if it errors. Then confirm exactly two policies are attached:

```bash
aws iam list-attached-role-policies --role-name "$ROLE_NAME" --query 'AttachedPolicies[].PolicyName' --output text
```

It should print `PowerUserAccess` and `terraform-pipeline-iam`. Do **not** attach `AdministratorAccess`.

**What this role can and can't do:** it can create and destroy any resource, including IAM roles and policies for the things Terraform builds. It can't touch Organizations, account settings or billing, and it can't change itself or the GitHub login. The one remaining gap: because it can create IAM roles, it could create a new admin role and use it. Closing that fully needs a permissions boundary on everything Terraform creates, which means changing the Terraform code.

**To check permissions without running a deploy** (replace the actions as needed). `allowed` means yes, `implicitDeny` or `explicitDeny` means no:

```bash
aws iam simulate-principal-policy \
  --policy-source-arn "arn:aws:iam::${ACCOUNT_ID}:role/${ROLE_NAME}" \
  --action-names ec2:CreateVpc iam:CreateRole organizations:CreateAccount \
  --resource-arns '*' --query 'EvaluationResults[].[EvalActionName,EvalDecision]' --output text
```

### Part 2: Alternative Manual AWS setup (AWS Console)

Use this instead of Part 2 when you want to click through the AWS Console yourself. It builds exactly the same things as the script: the GitHub login provider, the state bucket, the shared permissions policy and the role. **Do not do both.** If you ran the script, skip this whole section.

**Where each step happens.** Every step has a **Where** line:

- **AWS Console:** the AWS website, signed in to your account.
- **Terminal:** your shell. Only one step (2A.3) needs it, because the Console can't show you the value.
- **Text editor:** a scratch note where you keep the values you copy between steps.

| Step | Where | What you make |
|---|---|---|
| 2A.1 Collect your values | Console + Terminal | Account ID, subject string |
| 2A.2 OIDC provider | AWS Console | GitHub login provider |
| 2A.3 State bucket | AWS Console | S3 bucket |
| 2A.4 Permissions policy | AWS Console | `terraform-pipeline-iam` |
| 2A.5 Role | AWS Console | `role-for-repo-<REPO>` |
| 2A.6 Check the role | AWS Console | Nothing new, a check |
| 2A.7 Hand the ARN to Part 3 | Terminal | Part 3.1 uses it |

**Before you start.** Run step **2.0** in the terminal first (it only reads), or look in the Console yourself as each step says. Each step below also has a **Check first** line. Then sign in to the AWS Console with an admin user (the same account your terminal uses). Make a scratch note with these four lines. You fill them in as you go:

```text
ACCOUNT_ID  = 
SUB_PREFIX  = 
BUCKET      = 
REPO        = 
```

**Step 2A.1 Collect your values.**

1. **Where: AWS Console.** Click your account name at the top right. Copy the 12-digit **Account ID** into your note.
2. **Where: terminal.** Ask GitHub for the subject string. You can't see this value in the AWS Console, and you must not guess it. Newer repos have IDs in it:

   ```bash
   gh api "repos/$OWNER/$REPO/actions/oidc/customization/sub" --jq .sub_claim_prefix
   ```

   **You should see:** one line starting with `repo:`, for example `repo:Twolliston-CPG@331839760/my-repo@1507981337`. Copy it into your note as `SUB_PREFIX`. Copy the whole line and do **not** add `:*` yet.
   **If not:** if it prints nothing or an error, the GitHub repo doesn't exist yet. Finish Part 1.7 first.
3. Write your repo name and your bucket name in the note as `REPO` and `BUCKET`.

**Step 2A.2 Create the GitHub OIDC provider (once per AWS account).**

**Where: AWS Console.**

1. In the search bar at the top, type **IAM** and open it.
2. In the left menu choose **Identity providers**.
3. **Check first.** If the list already shows `token.actions.githubusercontent.com`, skip to 2A.3. Never make a second one.
4. Click **Add provider**.
5. For **Provider type**, choose **OpenID Connect**.
6. For **Provider URL**, enter `https://token.actions.githubusercontent.com`
7. Click **Get thumbprint**. (AWS fills it in for you.)
8. For **Audience**, enter `sts.amazonaws.com`
9. Click **Add provider**.

**You should see:** a green banner, and `token.actions.githubusercontent.com` in the Identity providers list.
**If not:** "Provider already exists" means it was created before. That's fine, so continue.

**Step 2A.3 Make sure the state bucket exists.**

**Where: AWS Console.**

1. In the search bar type **S3** and open it.
2. Look in the bucket list for your `BUCKET` name. If it's there, skip to 2A.4.
3. Click **Create bucket**.
4. **Bucket name:** your `BUCKET` value. Names are global, so if AWS says it's taken, pick another. Then update `bucket` in the `backend "s3"` block of `main.tf` to match, and commit that before the first push.
5. **AWS Region:** the same region as your `AWS_REGION` variable (for example `us-east-1`). Check the region name at the top right of the console.
6. **Block Public Access settings:** leave **Block all public access** ticked.
7. **Bucket Versioning:** choose **Enable**.
8. Leave everything else as it is. Click **Create bucket**.

**You should see:** a green banner and your bucket in the list.

**Step 2A.4 Create the permissions policy (once per AWS account).**

**Where: AWS Console.** This policy is shared by every repo's role. If it already exists, skip to 2A.5.

1. Open **IAM**, then **Policies** in the left menu.
2. **Check first.** Type `terraform-pipeline-iam` in the search box. If it appears, skip to 2A.5.
3. Click **Create policy**.
4. Above the editor, switch from **Visual** to **JSON**.
5. Delete everything in the editor, then paste the block below.
6. **Replace `<ACCOUNT_ID>` with your account ID in all four places** where it appears. The Console does not fill it in for you. Use your editor's find-and-replace if you can.

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Sid": "AllowIamForTerraformManagedResources",
         "Effect": "Allow",
         "Action": "iam:*",
         "Resource": "*"
       },
       {
         "Sid": "ProtectPipelineRoles",
         "Effect": "Deny",
         "Action": "iam:*",
         "Resource": "arn:aws:iam::<ACCOUNT_ID>:role/role-for-repo-*"
       },
       {
         "Sid": "ProtectGitHubOidcProvider",
         "Effect": "Deny",
         "Action": [
           "iam:DeleteOpenIDConnectProvider",
           "iam:UpdateOpenIDConnectProviderThumbprint",
           "iam:AddClientIDToOpenIDConnectProvider",
           "iam:RemoveClientIDFromOpenIDConnectProvider",
           "iam:TagOpenIDConnectProvider",
           "iam:UntagOpenIDConnectProvider"
         ],
         "Resource": "arn:aws:iam::<ACCOUNT_ID>:oidc-provider/token.actions.githubusercontent.com"
       },
       {
         "Sid": "ProtectThisPoliciesThemselves",
         "Effect": "Deny",
         "Action": [
           "iam:CreatePolicyVersion",
           "iam:DeletePolicy",
           "iam:DeletePolicyVersion",
           "iam:SetDefaultPolicyVersion"
         ],
         "Resource": "arn:aws:iam::<ACCOUNT_ID>:policy/terraform-pipeline-*"
       }
     ]
   }
   ```

7. Wait for the editor to finish checking. A red error means a typo, usually a missing comma or quote. A yellow warning is fine.
8. Click **Next**.
9. **Policy name:** `terraform-pipeline-iam` (exactly, because the policy's own deny rule matches this name). Click **Create policy**.

**You should see:** a green banner. Search for the policy and it appears under **Customer managed**.
**If not:** a search for `<ACCOUNT_ID>` in the editor finding anything means you missed a spot. Fix it before saving.

**Step 2A.5 Create the role.**

**Where: AWS Console.** Don't use the "Web identity" option. It builds its own subject from your owner and repo names and doesn't know about the ID in your subject string, so the pipeline would fail with "Not authorized to perform sts:AssumeRoleWithWebIdentity".

1. Open **IAM**, then **Roles**, then **Create role**.
2. For **Trusted entity type**, choose **Custom trust policy**.
3. Delete everything in the editor, then paste the block below.
4. **Replace `<ACCOUNT_ID>` and `<SUB_PREFIX>`** with the values from your note. In `<SUB_PREFIX>` keep the `:*` that's already after it in the block. It also covers pull requests and the `production` environment.

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [{
       "Effect": "Allow",
       "Principal": { "Federated": "arn:aws:iam::<ACCOUNT_ID>:oidc-provider/token.actions.githubusercontent.com" },
       "Action": "sts:AssumeRoleWithWebIdentity",
       "Condition": {
         "StringEquals": { "token.actions.githubusercontent.com:aud": "sts.amazonaws.com" },
         "StringLike":   { "token.actions.githubusercontent.com:sub": "<SUB_PREFIX>:*" }
       }
     }]
   }
   ```

5. Click **Next**. You're on **Add permissions**.
6. In the search box type `PowerUserAccess`. Tick the box next to **PowerUserAccess** (the AWS managed one).
7. Search again for `terraform-pipeline-iam`. Tick it as well. (Ticks stay when you change the search.)
8. Make sure **exactly two** policies are ticked. Do **not** tick `AdministratorAccess`. Click **Next**.
9. **Role name:** `role-for-repo-` followed by your exact repo name, for example `role-for-repo-my-repo`. The prefix matters, because the guardrail policy protects roles with that name. Names are limited to 64 characters.
10. Scroll down and click **Create role**.

**You should see:** a green banner, and the role in the list.
**If not:** "Invalid principal" or "Federated provider not found" means 2A.2 isn't finished, or `<ACCOUNT_ID>` is wrong. "MalformedPolicyDocument" means a missing comma or quote in the paste.

**Already made the role and getting "Not authorized to perform sts:AssumeRoleWithWebIdentity"?** Open the role, go to the **Trust relationships** tab, click **Edit trust policy**, and replace it with the block from step 4 with your values. Then click **Update policy**.

**Step 2A.6 Check the role.**

**Where: AWS Console.**

1. Open **IAM**, then **Roles**, and click your `role-for-repo-<REPO>`.
2. Click the **Permissions** tab. **You should see** exactly two policies: `PowerUserAccess` and `terraform-pipeline-iam`.
3. Click the **Trust relationships** tab. **You should see** your real account ID, `sts.amazonaws.com`, and your real repo string ending in `:*`. If you still see `<` or `>` anywhere, edit the trust policy.
4. At the top of the page, copy the **ARN**. It looks like `arn:aws:iam::<ACCOUNT_ID>:role/role-for-repo-<REPO>`. Put it in your note as `ROLE_ARN`.

**Step 2A.7 Hand the ARN to Part 3.**

**Where: terminal.** In the terminal where you set the Part 0 variables, run the next line. It only stores the value you just copied, and it doesn't change AWS:

```bash
export ROLE_ARN="<paste the ARN from your note>"
```

Then continue at **Part 3.1** (save it as the `AWS_ROLE_ARN` secret). Part 3.1 is needed here, because the script's `--set-secret` isn't doing it for you.

### Part 3: GitHub settings

**3.1 Save the role ARN as a repo secret.** The workflows read it as `AWS_ROLE_ARN`:

```bash
gh secret set AWS_ROLE_ARN --repo "$OWNER/$REPO" --body "$ROLE_ARN"
gh secret list --repo "$OWNER/$REPO"
```

Check: the list shows `AWS_ROLE_ARN`. No AWS access keys are needed or used.

**3.2 Create the `production` environment with a required reviewer.** The apply and destroy jobs use it, so they pause until you approve:

```bash
gh api -X PUT "repos/$OWNER/$REPO/environments/production" --input - <<EOF
{"reviewers":[{"type":"User","id":$(gh api user --jq .id)}]}
EOF
```

Check:

```bash
gh api "repos/$OWNER/$REPO/environments/production" --jq '[.protection_rules[] | select(.type=="required_reviewers") | .reviewers[].reviewer.login]'
```

It should list your GitHub login. If it returns an empty list or an error about the plan, the repo is private on a free plan and can't use required reviewers. Make the repo public or upgrade.

Prevent self-review stays off while you are the only reviewer, or you couldn't approve your own runs.

**3.3 Add collaborators** (skip if you work alone): Settings → Collaborators, or an org team, with Write access.

### Part 4: First commit and push

**4.1 Review, commit and push.** This is the first push, so it goes straight to `main` (branch protection comes next). `git status` lets you check what you are about to commit. It should list `main.tf`, `.gitignore`, `.github/` and `scripts/`:

```bash
git status -sb
git add -A
git commit -m "Add Terraform project and pipeline"
git push -u origin main
```

The push starts the deploy workflow. The plan runs, then the apply **waits for your approval**. For a first test, **approve** it only if you want the resources created. Otherwise open the run (`gh run view --web`) and choose **Reject**.

Check: the plan job succeeds. If `git commit` says `Author identity unknown`, set your name and email (D in "Before you start"). If `git push` is rejected with a message about the `workflow` scope, run `gh auth refresh -h github.com -s workflow` and push again. A red `Configure AWS Credentials` step with `Not authorized to perform sts:AssumeRoleWithWebIdentity` means the trust policy doesn't match this repo. See "Setup troubleshooting" below.

### Part 5: Protect `main`

Do this after the first push, so the setup commits above aren't blocked. This requires a pull request, requires the `Terraform Plan` check, blocks force pushes and deletion, and applies to admins too. Approvals are set to 0 while you are the only collaborator, because you can't approve your own PR:

```bash
gh api -X PUT "repos/$OWNER/$REPO/branches/main/protection" --input - <<'EOF'
{
  "required_status_checks": { "strict": false, "contexts": ["Terraform Plan"] },
  "enforce_admins": true,
  "required_pull_request_reviews": {
    "required_approving_review_count": 0,
    "dismiss_stale_reviews": true,
    "require_code_owner_reviews": false
  },
  "restrictions": null,
  "allow_force_pushes": false,
  "allow_deletions": false,
  "required_conversation_resolution": true
}
EOF
```

Check:

```bash
gh api "repos/$OWNER/$REPO/branches/main/protection" --jq '{checks: .required_status_checks.contexts, enforce_admins: .enforce_admins.enabled, force_push: .allow_force_pushes.enabled}'
```

It should show `Terraform Plan`, `enforce_admins: true` and `force_push: false`.

**When teammates join:** add them as collaborators, add their handles to `.github/CODEOWNERS`, then raise `required_approving_review_count` to 1 and set `require_code_owner_reviews` to true (Settings → Branches, or rerun the command with those values).

### Part 6: Test the whole setup

This part proves that every piece works before anyone relies on it. You make one tiny change and follow it through the whole pipeline. It creates a real VPC in AWS (it costs nothing) and then destroys it. Allow about 15 minutes.

Each step below has the same layout: **Run** (a block you can copy and paste whole), **You should see** (the result that means it worked), and **If not** (what to do). Two steps also need a few clicks in the browser, and those are marked **In the browser**. Run all the commands in one terminal.

| Step | What it proves |
| :--- | :--- |
| 6.1 Prepare | You start from a clean, current `main` |
| 6.2 Test change and PR | You can work on a branch and open a PR |
| 6.3 Plan check | The AWS login (OIDC role) works |
| 6.4 Direct push | Branch protection works |
| 6.5 Merge and apply | The approval gate and the apply work |
| 6.6 Destroy | Destroy, its approval gate and the role's delete permissions work |
| 6.7 Clean up | Your computer is back to a clean state |

#### 6.1 Prepare

Sets your variables, goes to the project folder, and makes sure you start clean and current. Replace the two example values first:

**Run:**

```bash
export OWNER=Twolliston-CPG                       # your GitHub user or org
export REPO=12.24.26_GitHub-Actions-with-Terraform   # your repo name (also your folder name)
cd ~/projects/TheoWAF/"$REPO"
gh repo set-default "$OWNER/$REPO"
git checkout main
git pull origin main
git status -sb
```

`gh repo set-default` tells the `gh` tool which repo to use. If your folder has more than one remote (for example you added an `upstream` remote), `gh` can pick the wrong one and open PRs, run workflows and read checks against the wrong repo.

**You should see:** the last line is `## main...origin/main` with no files listed under it.

**If not:** files listed under it means you have uncommitted changes. Commit or discard them first. `no such file or directory` means the folder name or path is wrong. If `gh` later says `No commits between ...` or lists PRs from a different repo, rerun `gh repo set-default "$OWNER/$REPO"`.

#### 6.2 Make a test change and open a pull request

Creates a branch, adds a harmless comment line to `main.tf` (no resources change), and opens a PR.

**Run:**

```bash
git checkout -b test/pipeline-check
printf '\n# Pipeline test\n' >> main.tf
git diff main.tf
git add main.tf
git commit -m "Test the pipeline"
git push -u origin HEAD
gh pr create --base main --fill
```

**You should see:** `git diff` shows only the two added lines (a blank line and `# Pipeline test`), and the last command prints a link ending in `/pull/<number>`.

**If not:** if `git push` hangs or reports a network error, wait a minute and run just that line again. If `gh pr create` says a PR already exists, a previous test branch is still open. Close it with `gh pr close <number> --delete-branch` and start from 6.1.

#### 6.3 Read the plan check

The plan check starts by itself when the PR opens. It signs in to AWS with the role, so a pass here proves the OIDC setup. A PR never changes AWS.

**Run:**

```bash
gh pr checks --watch
gh pr view --json comments --jq '.comments[].body' | grep -m1 "Plan:"
```

**You should see:** a line starting `Terraform Plan` with `pass`, then the plan summary `Plan: 1 to add, 0 to change, 0 to destroy.` (the VPC `tf-actions-vpc`).

**In the browser (optional):** run `gh pr view --web` to read the full plan in the **Terraform Plan** comment. Click **Show plan**.

**If not:**
- `fail` on the check: open it with `gh pr checks` and read the failing step. Common causes are in "Setup troubleshooting" below. Fix the cause, then run `git push` to rerun it.
- No `Plan:` line printed: the comment may not be posted yet. Wait 20 seconds and run the second command again.

#### 6.4 Check that you can't push to `main` directly

First it reads the protection rule. Only if the rule is correct does it make a **brand-new empty commit that belongs to no pull request** and try to push it to `main`, which must be refused. The `if` makes sure the push never runs against an unprotected `main`.

**Do not test by pushing your PR's own branch to `main`** (for example `git push origin HEAD:main` from `test/pipeline-check`). GitHub treats that as merging the PR when its checks are green, so it is accepted even though protection is on. It would merge your test PR early and start a deploy.

**Run:**

```bash
if gh api "repos/$OWNER/$REPO/branches/main/protection" \
  --jq '(.enforce_admins.enabled == true) and (.allow_force_pushes.enabled == false) and (.required_status_checks.contexts | index("Terraform Plan") != null)' \
  | grep -q true; then
  echo "Protection looks correct. Trying a direct push of a new commit (it should be refused)..."
  git checkout main
  git checkout -b test/direct-push
  git commit --allow-empty -m "Direct push test (should be rejected)"
  git push origin HEAD:main
  git checkout test/pipeline-check
  git branch -D test/direct-push
else
  echo "Main is NOT protected correctly. Do not push. Finish Part 5 first."
fi
```

The last two lines switch you back to your test branch and delete the throwaway one, so 6.5 starts from the right place.

**You should see:** `Protection looks correct...`, then a rejection that includes `GH006: Protected branch update failed`, `Changes must be made through a pull request` and `Required status check "Terraform Plan" is expected`, ending with `protected branch hook declined`. That rejection is the result you want.

**If not:**
- `Main is NOT protected correctly`: go back and finish Part 5, then rerun this step.
- The push is **accepted**: protection isn't working. An empty commit is now on `main` and may have started a deploy, whose apply still waits for your approval. Reject that run in the browser, then redo Part 5.

#### 6.5 Merge and approve the apply

Merges the PR, which starts the deploy workflow. The plan job runs, and then the apply job **pauses for your approval**. You approve it in the browser, then confirm the VPC exists.

**Run (merge and find the run):**

```bash
gh pr merge test/pipeline-check --squash --delete-branch
sleep 10
RUN=$(gh run list --workflow "Deploy Infrastructure with Terraform" --limit 1 --json databaseId --jq '.[0].databaseId')
echo "Deploy run: $RUN"
gh run view "$RUN" --web
```

**In the browser:** on the run page, **Terraform Plan** turns green and **Terraform Apply** shows **Waiting for review**. Click **Review deployments**, tick `production`, and click **Approve and deploy**.

**Run (after you approve):**

```bash
gh run watch "$RUN"
aws ec2 describe-vpcs --region "$AWS_REGION" --filters Name=tag:Name,Values=tf-actions-vpc --query 'Vpcs[].VpcId' --output text
```

**You should see:** the run finishes with both jobs successful, and the second command prints one VPC id such as `vpc-0abc123...`. The Apply log ends with `Apply complete! Resources: 1 added, 0 changed, 0 destroyed.`

**If not:**
- The apply **starts without waiting**: the `production` environment has no required reviewers. Fix Part 3.2. Note that it has now deployed.
- `RUN` is empty or the wrong run: wait a few more seconds, run the `RUN=...` line again, and check the printed number.
- The second command prints nothing: the apply failed or you used a different region. Read the Apply job's log.

#### 6.6 Destroy it

Starts the destroy workflow. `confirm=DESTROY` is the safety check. It pauses for the same approval.

**Run (start it and find the run):**

```bash
gh workflow run "Terraform Destroy" --ref main -f confirm=DESTROY
sleep 10
DRUN=$(gh run list --workflow "Terraform Destroy" --limit 1 --json databaseId --jq '.[0].databaseId')
echo "Destroy run: $DRUN"
gh run view "$DRUN" --web
```

**In the browser:** click **Review deployments**, tick `production`, and click **Approve and deploy**.

**Run (after you approve):**

```bash
gh run watch "$DRUN"
gh run view "$DRUN" --log | grep "Destroy complete"
aws ec2 describe-vpcs --region "$AWS_REGION" --filters Name=tag:Name,Values=tf-actions-vpc --query 'Vpcs[].VpcId' --output text
```

**You should see:** the run succeeds, `Destroy complete! Resources: 1 destroyed.` is printed, and the last command prints **nothing** (the VPC is gone).

**If not:** `DRUN` shows an old run: wait a few seconds and rerun the `DRUN=...` line. A red run with `AccessDenied` in the log means the role is missing a delete permission. Check the role's two policies (Part 2.6).

#### 6.7 Clean up your computer

Returns you to an up-to-date `main` and removes the test branch.

**Run:**

```bash
git checkout main
git pull origin main
git fetch --prune
git branch -D test/pipeline-check
git status -sb
```

**You should see:** the last line is `## main...origin/main`.

**If not:** `branch 'test/pipeline-check' not found` is fine, because `gh pr merge --delete-branch` already removed it.

#### Result

Everything works if you saw all of these:

- [ ] The PR plan check passed and showed `Plan: 1 to add` (6.3)
- [ ] The direct push to `main` was rejected (6.4)
- [ ] The apply waited for your approval and then created the VPC (6.5)
- [ ] The destroy waited for your approval and then removed it (6.6)

If any step failed, see the table below.

### Part 7: Remove a repo and its AWS setup (cleanup)

Use this when you are finished with a repo and want to delete it and everything it created in AWS. **The order matters, and deleting the GitHub repo and the local folder cannot be undone**, so do the parts in order and read each check.

What gets removed, and what stays:

| Item | Removed? |
| :--- | :--- |
| Resources Terraform created (the VPC and anything else) | Yes, by the destroy workflow (7.2) |
| The IAM role that trusts this repo (normally `role-for-repo-<REPO>`, but see the rename note in 7.1) | Yes (7.3) |
| The repo's state file in the S3 bucket | Yes (7.4) |
| The GitHub repo, its secrets, environment and run history | Yes (7.6) |
| The local folder | Yes (7.7) |
| The shared guardrail policy `terraform-pipeline-iam`, the GitHub OIDC provider and the state bucket | **No.** Other repos use them. Remove them only when you delete the **last** repo (7.5). |
| Your own IAM user and its access key | **No.** They are not part of any repo |

#### 7.1 Prepare

Sets your variables, goes to the repo folder, and works out which state file belongs to this repo. Replace the two example values first (`OWNER` and `REPO`). `BUCKET` is read from this repo's `main.tf`, so it is always the bucket this repo really uses, on any AWS account:

**Run:**

```bash
export OWNER=Twolliston-CPG                          # your GitHub user or org
export REPO=GitHub-Actions-with-Terraform_modified  # the repo's CURRENT name (also its folder name)
cd ~/projects/TheoWAF/"$REPO"
gh repo set-default "$OWNER/$REPO"
export BUCKET=$(sed -n 's/^[[:space:]]*bucket[[:space:]]*=[[:space:]]*"\(.*\)".*/\1/p' main.tf | head -1)
export STATE_KEY=$(sed -n 's/^[[:space:]]*key[[:space:]]*=[[:space:]]*"\(.*\)".*/\1/p' main.tf | head -1)
export REPO_ID=$(gh api "repos/$OWNER/$REPO" --jq .id)
for r in $(aws iam list-roles --query "Roles[?starts_with(RoleName,'role-for-repo-')].RoleName" --output text); do
  aws iam get-role --role-name "$r" --query 'Role.AssumeRolePolicyDocument.Statement[0].Condition.StringLike' --output text | grep -q "@${REPO_ID}:" && export ROLE_NAME="$r"
done
echo "Repo:      $OWNER/$REPO (ID $REPO_ID)"
echo "Role:      ${ROLE_NAME:-<none found>}"
echo "Bucket:    $BUCKET"
echo "State key: $STATE_KEY"
```

**You should see:** all four lines print real values. `Role` is the role whose trust policy names this repo's ID. `Bucket` is the state bucket from `main.tf`, and `State key` should look like `master/<something>/state`.

**If not:** an empty `Bucket` or `State key` means `main.tf` has no `bucket` or `key` line in its backend block. Open it and find the value by hand, then `export BUCKET=<the value>` or `export STATE_KEY=<the value>`. `Role: <none found>` means no role trusts this repo, for example because it was already deleted. In that case skip 7.3.

**If the repo was renamed (Part 8).** Two things can differ from the repo name, and 7.1 handles both by looking them up instead of guessing:

- **The role name.** The lookup matches on the repo **ID**, which never changes in a rename, so it finds the right role even if its name still has the old repo name. If you also see an extra `role-for-repo-<old name>` in the list from 7.5, it is left over from a rename (8.6 deletes it). Remove it in 7.3 by setting `ROLE_NAME` to that name and running 7.3 again.
- **The state key.** A rename does not change the `key` in `main.tf`, so it can still contain the old repo name. Use the value printed here. Never build the key from `$REPO`.

#### 7.2 Destroy what Terraform created

Do this **before** deleting the role or the state. Once they are gone, Terraform can no longer find or delete the resources, and they would keep running (and costing money) in AWS.

**Run:**

```bash
gh workflow run "Terraform Destroy" --ref main -f confirm=DESTROY
sleep 10
DRUN=$(gh run list --workflow "Terraform Destroy" --limit 1 --json databaseId --jq '.[0].databaseId')
echo "Destroy run: $DRUN"
gh run view "$DRUN" --web
```

**In the browser:** click **Review deployments**, tick `production`, and click **Approve and deploy**.

**Run (after you approve):**

```bash
gh run watch "$DRUN"
aws s3 cp "s3://$BUCKET/$STATE_KEY" - | python3 -c "import json,sys; print('resources left in state:', len(json.load(sys.stdin)['resources']))"
```

**You should see:** the run succeeds, and `resources left in state: 0`.

**If not:** do **not** continue while the number is above 0, or the run failed. Read the destroy job's log, fix it, and rerun. If the repo has never deployed, there is no state file, and `aws s3 cp` prints `Key ... does not exist`. In that case skip to 7.3.

#### 7.3 Delete the repo's IAM role

Run this as **your own AWS user**, not from a workflow. The guardrail policy stops the pipeline role from changing pipeline roles, which is intended. It uses `ROLE_NAME` from 7.1, so check the `Deleting role:` line names the role you expect before you continue. First it detaches the role's policies, then it deletes the role.

**Run:**

```bash
echo "Deleting role: $ROLE_NAME"
for arn in $(aws iam list-attached-role-policies --role-name "$ROLE_NAME" --query 'AttachedPolicies[].PolicyArn' --output text); do
  aws iam detach-role-policy --role-name "$ROLE_NAME" --policy-arn "$arn"
done
aws iam delete-role --role-name "$ROLE_NAME"
aws iam get-role --role-name "$ROLE_NAME" 2>&1 | head -1
```

**You should see:** the last line says `NoSuchEntity` (the role no longer exists).

**If not:** `DeleteConflict ... must delete policies first` means the role still has an inline policy. List it with `aws iam list-role-policies --role-name "$ROLE_NAME"` and remove it with `aws iam delete-role-policy --role-name "$ROLE_NAME" --policy-name <name>`, then rerun the delete.

#### 7.4 Delete the repo's state file

Removes the (now empty) state file and its lock file from the shared bucket. **Only this repo's key is touched.** Other repos' state files sit under other keys in the same bucket and are not affected.

**Run:**

```bash
aws s3 ls "s3://$BUCKET/$STATE_KEY"
aws s3 rm "s3://$BUCKET/$STATE_KEY"
aws s3 rm "s3://$BUCKET/$STATE_KEY.tflock"
aws s3 ls "s3://$BUCKET/$STATE_KEY"
```

**You should see:** the first command lists one file, and the last command prints nothing.

**If not:** if the bucket has versioning turned on, old versions stay behind. Check with `aws s3api get-bucket-versioning --bucket "$BUCKET"`. If it says `Enabled`, list the versions with `aws s3api list-object-versions --bucket "$BUCKET" --prefix "$STATE_KEY"` and delete them with `aws s3api delete-object --bucket "$BUCKET" --key "$STATE_KEY" --version-id <id>`.

#### 7.5 Shared items (only when this was the last repo)

Skip this unless you are removing **every** repo that uses this AWS account setup. First check whether any pipeline roles are left:

**Run:**

```bash
aws iam list-roles --query "Roles[?starts_with(RoleName,'role-for-repo-')].RoleName" --output text
```

**You should see:** other repos' roles listed. In that case **stop here and leave the shared items alone.** If it prints nothing, nothing uses them any more, and you may remove them:

```bash
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
aws iam delete-policy --policy-arn "arn:aws:iam::${ACCOUNT_ID}:policy/terraform-pipeline-iam"
aws iam delete-open-id-connect-provider --open-id-connect-provider-arn "arn:aws:iam::${ACCOUNT_ID}:oidc-provider/token.actions.githubusercontent.com"
```

If `delete-policy` says the policy has more than one version, delete the non-default versions first with `aws iam list-policy-versions` and `aws iam delete-policy-version`, then retry. Detach the policy from every role before deleting it (7.3 does this for each repo's role).

The state bucket is not deleted here. It may hold other projects' state. If you are sure it is yours alone, empty and delete it by hand in the S3 console.

**Recreating the shared items later.** Both are safe to remove and rebuild. You lose nothing but the setup time:

- **OIDC provider:** run step 2.1 again. It creates `token.actions.githubusercontent.com` once per AWS account.
- **`terraform-pipeline-iam` policy:** run step 2.5 again. The full policy JSON is in that step, so the runbook is the only copy you need.
- **Per-repo roles:** each new repo needs its own role from steps 2.3, 2.4 and 2.6, or run `scripts/setup-aws-role.sh`. It recreates the provider and the policy if they are missing, so on a fresh account the script alone rebuilds everything except the state bucket (2.2).
- **Order matters:** create the provider and the policy first, then the role. The role's trust policy points at the provider, and the role attaches the policy.

#### 7.6 Check nothing is unsaved, then delete the GitHub repo

Deleting the repo removes its code, pull requests, secrets, environments and run history for good. Check first that you have no work that exists only on your computer.

**Run (check):**

```bash
git status -sb
git log origin/main..HEAD --oneline
```

**You should see:** the first line of `git status` is `## main...origin/main` with no files listed, and the second command prints nothing. If anything is listed, commit and push it, or accept losing it.

**Run (delete).** The first command adds the permission `gh` needs to delete repos. It opens a browser for you to confirm. The second command asks you to retype the repo name:

```bash
gh auth refresh -s delete_repo
gh repo delete "$OWNER/$REPO"
```

**You should see:** `Deleted repository <OWNER>/<REPO>`.

**If not:** `Must have admin rights to Repository` means you aren't an admin of it, so ask the owner to delete it.

#### 7.7 Delete the local folder

Last, because it is the only copy of any `main.tf` or notes you might still want. Check the path in the first line. The `${REPO:?}` makes the command stop with an error if `REPO` is empty, so it can never run against the wrong folder.

**Run:**

```bash
cd ~
ls ~/projects/TheoWAF/"${REPO:?}"
rm -rf ~/projects/TheoWAF/"${REPO:?}"
ls ~/projects/TheoWAF/"$REPO" 2>&1 | head -1
```

**You should see:** the first `ls` shows the repo's files, and the last line says `No such file or directory`.

#### 7.8 Final check

**Run:**

```bash
aws iam get-role --role-name "$ROLE_NAME" 2>&1 | head -1
aws s3 ls "s3://$BUCKET/$STATE_KEY" 2>&1 | head -1
gh repo view "$OWNER/$REPO" 2>&1 | head -1
aws ec2 describe-vpcs --region "$AWS_REGION" --filters Name=tag:Name,Values=tf-actions-vpc --query 'Vpcs[].VpcId' --output text
```

**You should see:** `NoSuchEntity` for the role, nothing for the state file, `Could not resolve to a Repository` for the repo, and nothing for the VPC list. Adjust the VPC filter to whatever your Terraform created.

### Part 8: Rename a repo

Use this when you want a new repo name, on GitHub and on your computer. **Do the steps in order.** The rename breaks the AWS login until 8.4 is done, because the login checks the repo name.

**Why the AWS login breaks.** With immutable subject claims (Part 2.3), the subject GitHub sends includes the repo name, for example `repo:OWNER@123/my-repo@456`. The role trusts the old name only. After a rename, GitHub sends the new name and AWS says "Not authorized to perform sts:AssumeRoleWithWebIdentity". The repo ID part stays the same, so only the name changes.

**Where each step happens.**

| Step | Where | What changes |
|---|---|---|
| 8.1 Set variables | Terminal | Nothing |
| 8.2 Rename on GitHub | Terminal | GitHub repo name |
| 8.3 Rename locally | Terminal | `origin` URL and folder name |
| 8.4 New AWS role | Terminal (script) | New role, `AWS_ROLE_ARN` secret |
| 8.5 Check the pipeline | Terminal | Nothing is created |
| 8.6 Delete the old role | Terminal | Old role removed |

**8.1 Set your variables (terminal).** Use the exact current name and the name you want. Only letters, numbers, `.`, `-` and `_` are allowed:

```bash
export OWNER=<your GitHub user or org>
export OLD_REPO=<current repo name>
export NEW_REPO=<new repo name>
cd ~/projects/TheoWAF/"$OLD_REPO"
git status -sb
gh run list -R "$OWNER/$OLD_REPO" --limit 3
```

**You should see:** your branch is in sync with `origin`, and no run is `in_progress` or `waiting`.
**If not:** commit or push your work first, and approve or reject any waiting run. A run that is in progress during the rename can fail.

**8.2 Rename the repo on GitHub (terminal).**

```bash
gh repo rename "$NEW_REPO" -R "$OWNER/$OLD_REPO" --yes
gh repo view "$OWNER/$NEW_REPO" --json name,id --jq '.name+" "+.id'
```

**You should see:** the new name and the same repo ID as before. GitHub redirects the old URL, but don't rely on that. The next step updates your local copy.
**If not:** "name already exists" means the new name is taken on your account. Pick another and rerun 8.2.

**8.3 Update your computer (terminal).** Point `origin` at the new URL, then rename the folder. Do this from inside the folder first, then move up one level:

```bash
git remote set-url origin "https://github.com/$OWNER/$NEW_REPO.git"
git fetch origin
cd ~/projects/TheoWAF
mv "$OLD_REPO" "$NEW_REPO"
cd "$NEW_REPO"
gh repo set-default "$OWNER/$NEW_REPO"
git status -sb
```

**You should see:** `fetch` runs with no error and `git status -sb` shows `## main...origin/main`. If you cloned with SSH, use `git@github.com:$OWNER/$NEW_REPO.git` in the first line instead.

**8.4 Create a role that matches the new name (terminal, script).** IAM can't rename a role, so you make a new one named `role-for-repo-<NEW_REPO>`. The script builds the trust policy from the new subject, attaches the two policies, and updates the `AWS_ROLE_ARN` secret. Run it from the renamed folder. Do a dry run first:

```bash
scripts/setup-aws-role.sh --owner "$OWNER" --repo "$NEW_REPO" --dry-run
scripts/setup-aws-role.sh --owner "$OWNER" --repo "$NEW_REPO" --set-secret
```

**You should see:** the dry run lists a role named `role-for-repo-<NEW_REPO>` and a trusted subject with the new name. The real run ends with `Done`, every permission line starts with `ok`, and `gh secret list -R "$OWNER/$NEW_REPO"` shows `AWS_ROLE_ARN` with a fresh time.
**If not:** a role name longer than 64 characters fails, so use a shorter repo name.

*Quick option, if you don't mind the old role name.* Instead of a new role, you can edit the old role's trust policy to the new subject. It works, but the role name then no longer matches the repo, which is confusing later. To do that, read the new subject with `gh api "repos/$OWNER/$NEW_REPO/actions/oidc/customization/sub" --jq .sub_claim_prefix`, then follow Part 2.4 to write the file. Finish with `aws iam update-assume-role-policy --role-name "role-for-repo-$OLD_REPO" --policy-document "file://$TRUST_FILE"`. Skip 8.6 if you do this.

**8.5 Check the pipeline (terminal).** Start a deploy, wait for the Plan job to pass, and cancel the run at the approval step. Nothing is created, because the apply job is still waiting:

```bash
gh workflow run terraform-apply.yml -R "$OWNER/$NEW_REPO"
sleep 10
RUN_ID=$(gh run list -R "$OWNER/$NEW_REPO" --workflow terraform-apply.yml --limit 1 --json databaseId --jq '.[0].databaseId')
gh run view "$RUN_ID" -R "$OWNER/$NEW_REPO" --json status,jobs --jq '.status, (.jobs[]|"\(.name): \(.status) \(.conclusion)")'
```

**You should see:** `Terraform Plan: completed success` and `Terraform Apply: waiting`. Rerun the last command if the plan is still running. Then cancel:

```bash
gh run cancel "$RUN_ID" -R "$OWNER/$NEW_REPO"
```

**If not:** a failed Plan job with "Not authorized to perform sts:AssumeRoleWithWebIdentity" means the role's trust policy doesn't match the new name. Rerun 8.4. If the plan step fails on the state, check the `key` in `main.tf`. It is only a text label and does not need to change.

**8.6 Delete the old role (terminal).** Only do this after 8.5 passed. The old role still has full create-and-destroy access, so don't leave it behind:

```bash
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
OLD_ROLE="role-for-repo-$OLD_REPO"
aws iam detach-role-policy --role-name "$OLD_ROLE" --policy-arn arn:aws:iam::aws:policy/PowerUserAccess
aws iam detach-role-policy --role-name "$OLD_ROLE" --policy-arn "arn:aws:iam::${ACCOUNT_ID}:policy/terraform-pipeline-iam"
aws iam delete-role --role-name "$OLD_ROLE"
aws iam list-roles --query "Roles[?starts_with(RoleName,'role-for-repo-')].RoleName" --output text
```

**You should see:** the last line lists `role-for-repo-<NEW_REPO>` and not the old one.

**What does not change.** The `AWS_ROLE_ARN` secret name, the `production` environment, branch protection and the required `Terraform Plan` check all carry over with the rename. The state file stays where it is, because the `key` in `main.tf` is just a label. If your state key contains the old repo name, leave it. **Part 7 cleanup later:** use the new repo name for `REPO`, and read the state key from `main.tf` as Part 7.1 does. Don't assume it matches the repo name.

### Setup troubleshooting

| Symptom | Cause and fix |
| :--- | :--- |
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` | The role's `sub` condition doesn't match the repo. Rerun 2.3 and compare it with the role's trust policy (`aws iam get-role --role-name "$ROLE_NAME" --query Role.AssumeRolePolicyDocument`). Repo renamed or recreated? The IDs changed, so update the trust policy. |
| `Could not load credentials` or `role-to-assume` is empty | The `AWS_ROLE_ARN` secret is missing or misspelled. Redo 3.1. |
| `Error acquiring the state lock` or `AccessDenied` on the bucket | The role can't reach the bucket, or the bucket name in `main.tf` is wrong. Check 2.2 and the role's permissions. |
| Apply or destroy runs without pausing | The `production` environment has no required reviewers. Redo 3.2. |
| Plan comment never appears | The plan workflow needs `pull-requests: write` and the PR must come from a branch in this repo, not a fork. |
| `git push origin main` is accepted | Branch protection isn't on, or `enforce_admins` is false. Redo Part 5. |
| Terraform wants to create resources that already exist | The `key` in `main.tf` changed, so Terraform sees an empty state. Put the old key back. |

## Making a change

Start from an up-to-date `main`. Never commit to `main` directly.

**1. Get the latest `main`.** This switches you to `main` and downloads any new commits from GitHub, so your branch starts from the current code:

```bash
git checkout main
git pull origin main
```

**2. Make your own branch.** This creates a separate copy to work in, so `main` stays untouched. Replace the name with your own:

```bash
git checkout -b <your-name>/<short-description>
```

**3. Edit the Terraform files,** then check them locally.

`terraform fmt` fixes formatting. The pipeline fails if formatting is wrong:

```bash
terraform fmt -recursive
```

`terraform init -backend=false` sets up Terraform without connecting to the shared state, and `terraform validate` checks the code for errors:

```bash
terraform init -backend=false
terraform validate
```

**4. Save your changes as a commit.** `git add` picks the files to include, and `git commit` saves them with a message:

```bash
git add <files>
git commit -m "Describe the change"
```

**5. Upload your branch to GitHub:**

```bash
git push -u origin HEAD
```

**6. Open a pull request.** This asks for your branch to be merged into `main` and starts the plan check:

```bash
gh pr create --base main --fill
```

## Review the plan

**1. Wait for the plan check to finish.** This watches the checks live and returns when they're done:

```bash
gh pr checks --watch
```

**2. Read the plan.** This opens the PR in your browser. Find the plan comment, which lists what will be added, changed or destroyed:

```bash
gh pr view --web
```

**3. Reviewers should read the plan, not only the code diff.** Look for unexpected `destroy` or `replace` lines.

**4. To change the plan,** push more commits to the same branch. The comment updates in place. If the plan fails, fix the cause (formatting, validation or the Terraform error) and push again.

## Merge and deploy

**1. Merge the PR** after it is approved and the plan is green. `--squash` combines your commits into one, and `--delete-branch` removes the branch on GitHub afterward:

```bash
gh pr merge --squash --delete-branch
```

This starts the plan job. The apply job then **pauses and waits for approval** (it uses the `production` environment). Nothing in AWS changes until a reviewer approves.

**2. Approve the apply.** Open the run, read the plan output in the `Terraform Plan` job, and check it matches what you reviewed on the PR. Then click **Review deployments**, tick `production`, and choose **Approve and deploy** (or **Reject**). To find the run:

```bash
gh run list --limit 3
gh run view --web
```

**3. Watch the apply.** This follows the current run live:

```bash
gh run watch
```

Confirm the log ends with `Apply complete!` and that the resource counts match the plan you reviewed.

**4. Update your local copy.** The merge happened on GitHub, so download it:

```bash
git checkout main
git pull origin main
```

If git refuses because of uncommitted changes, commit them or run `git stash` first, then `git stash pop` afterward.

## Check that `main` is up to date

**1. Compare your `main` with GitHub's.** `git fetch` downloads new commits without changing your files, and `git status -sb` shows how your branch compares:

```bash
git fetch origin && git status -sb
```

Read the first line:
- `## main...origin/main` with nothing after it means you're up to date.
- `[behind N]` means GitHub has newer commits. Run `git pull origin main`.
- `[ahead N]` means you have commits that aren't pushed yet.
- A different branch name at the start means you're not on `main`. Run `git checkout main` first.

**2. For an exact yes/no,** this prints two numbers: commits only on your `main`, then commits only on GitHub's `main`. `0 0` means they match:

```bash
git rev-list --left-right --count main...origin/main
```

Uncommitted edits show as ` M filename` and don't affect this check.

## Tear down

Anyone with write access can start this, but it pauses for approval from a `production` reviewer before it deletes anything. Tell the team first.

**1. Run the destroy workflow.** This deletes everything Terraform manages. The `confirm=DESTROY` part is the safety check:

```bash
gh workflow run "Terraform Destroy" --ref main -f confirm=DESTROY
```

**2. Watch it finish.** Confirm the log says `Destroy complete!`:

```bash
gh run watch
```

The next merge to `main` will create the resources again.

## Rules of thumb

- **One apply at a time.** Don't merge two PRs back to back. Wait for the first apply to finish. The apply workflow has no `concurrency` guard yet.
- **Don't change the backend `key` in `main.tf`** unless you are deliberately moving state. A new key means an empty state: Terraform plans to create everything again while the existing resources stay in AWS, untracked. Change it only while nothing is deployed.
- **Never commit** `.tfstate`, `*.tfvars`, `.pem` or keys. `.gitignore` covers most of these.
- **`gh` and multiple remotes:** if the folder has an extra remote such as `upstream`, `gh` may default to that repo. Run `gh repo set-default "$OWNER/$REPO"`, or pass `-R "$OWNER/$REPO"`, to be sure.
- **Forks:** PRs from forks don't get repo secrets or OIDC tokens, so the plan fails there. Work from branches in this repo.
- **The plan uses `-lock=false`,** so it does not block an apply, but it can read state mid-apply.

## Known gaps / suggested improvements

1. Add `concurrency` to the apply workflow so two applies can't overlap.
2. Add a permissions boundary so roles Terraform creates can't exceed the pipeline role's own limits. Without it, the pipeline role could create an admin role through IAM (see 2.6).
3. Pin `terraform_version` (currently `latest`) and commit `.terraform.lock.hcl` (currently in `.gitignore`).
