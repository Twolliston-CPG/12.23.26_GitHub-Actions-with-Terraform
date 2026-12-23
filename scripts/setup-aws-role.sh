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
