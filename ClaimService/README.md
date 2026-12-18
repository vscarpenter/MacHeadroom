# System Headroom Direct release bucket IaC

The legacy App Store purchase-transfer (`ClaimService`) API, Lambda functions,
DynamoDB table, HMAC secret, web claim page, and in-app `DirectEditionClaim`
flow have been retired. System Headroom Direct is distributed as a free
download from [macheadroom.com](https://www.macheadroom.com) with no purchase
claim or token.

## Why this template remains

The original SAM stack (`system-headroom-direct-claims`) created the live S3
`ReleaseBucket` that stores notarized Direct DMGs and `latest.json` under
`updates/`. `template.yaml` retains the `ReleaseBucket` resource with its
original logical ID, `DeletionPolicy: Retain`, `UpdateReplacePolicy: Retain`,
encryption, versioning, and public-access block so updating the stack does not
replace or delete the bucket.

## Before updating the existing stack

- **Create and inspect a change set first.** Confirm `ReleaseBucket` has no
  replacement (`Replacement: False` or unchanged).
- **Orphaned & removed resources:**
  - `ClaimsTable` (DynamoDB) previously had `DeletionPolicy: Retain`, so
    updating the stack removes it from CloudFormation management while leaving
    the physical table intact as an orphan until you explicitly delete it.
  - `ClaimHashSecret`, `ClaimsApi`, `ClaimFunction`, `HandoffFunction`, and
    `HealthFunction` had no `Retain` policy and will be deleted on update.
- **Bucket policy (out-of-band):** The CloudFront OAC `s3:GetObject` bucket
  policy is managed outside this template (do not attach a standalone
  `AWS::S3::BucketPolicy` here without including the OAC statement, or live
  downloads will return `403`). Ensure that bucket policy includes a `Deny`
  statement when `aws:SecureTransport` is `false`.
- Clean up any retired `/direct/api/*` or `/direct/claim/*` CloudFront
  behaviors separately in the website distribution config if they are still
  present.

## Validation

```bash
aws cloudformation validate-template --template-body file://ClaimService/template.yaml
```
