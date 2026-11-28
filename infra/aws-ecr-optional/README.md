# Optional: AWS ECR instead of GHCR

Not used by default. On AWS's **Free plan**, ECR is blocked by an AWS-managed service control
policy. Upgrade the account to the Paid plan to lift it (set a billing budget alert first).

To switch back to ECR:
1. Replace `AWS_ACCOUNT_ID` in `deployer-iam-policy.json` with your account ID, attach it to your IAM user, then run `terraform apply` in `terraform/`.
2. In `ci.yml` `publish`: use `aws-actions/configure-aws-credentials` (role = `gha_role_arn` output)
   plus `aws-actions/amazon-ecr-login`, and drop `packages: write`.
3. Point the overlay image and the Kyverno `imageReferences` at the ECR repo URL. Add
   `imagePullSecrets: [ecr-pull]` to the ServiceAccount and `imageRegistryCredentials` to the
   verify policy, and cron `ecr-pull-secret.sh`, because ECR tokens expire after 12h.
