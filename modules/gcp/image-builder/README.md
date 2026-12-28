# image-builder

Who builds the devbox image (`.github/workflows/devbox-nixos.yml`, the NixOS
flake): one GitHub Actions workflow file, on one branch of one repository (by
ID), through Workload Identity Federation, with no key anywhere. It acts as the
`devbox-image-builder` service account, which may upload to the images bucket
and whose custom role covers making an image from an upload and pruning the
family. An IAM condition limits that to images named `devbox-image-*`, so it
can't touch the devbox or its data disk. Pull requests act as the weaker
`devbox-image-tester` instead (`test.tf`): throwaway `devbox-image-test-*`
images only.

See [`../workspace/README.md`](../workspace/README.md#the-image).

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| terraform | >= 1.9 |
| google | ~> 7.0 |

## Providers

| Name | Version |
|------|---------|
| google | ~> 7.0 |

## Modules

No modules.

## Resources

| Name | Type |
|------|------|
| [google_iam_workload_identity_pool.github](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/iam_workload_identity_pool) | resource |
| [google_iam_workload_identity_pool.github_test](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/iam_workload_identity_pool) | resource |
| [google_iam_workload_identity_pool_provider.devbox_image](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/iam_workload_identity_pool_provider) | resource |
| [google_iam_workload_identity_pool_provider.devbox_image_test](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/iam_workload_identity_pool_provider) | resource |
| [google_project_iam_custom_role.builder](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_iam_custom_role) | resource |
| [google_project_iam_custom_role.tester](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_iam_custom_role) | resource |
| [google_project_iam_member.builder](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_iam_member) | resource |
| [google_project_iam_member.tester](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_iam_member) | resource |
| [google_service_account.builder](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_account) | resource |
| [google_service_account.tester](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_account) | resource |
| [google_service_account_iam_member.tester_workflow](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_account_iam_member) | resource |
| [google_service_account_iam_member.workflow](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_account_iam_member) | resource |
| [google_storage_bucket.images](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/storage_bucket) | resource |
| [google_storage_bucket_iam_member.builder](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/storage_bucket_iam_member) | resource |
| [google_storage_bucket_iam_member.tester](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/storage_bucket_iam_member) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| github\_branch | The only branch whose runs of the workflow are trusted. | `string` | `"main"` | no |
| github\_repository | OWNER/REPO whose workflow builds the images. | `string` | n/a | yes |
| github\_repository\_id | That repository's numeric ID: names can be reused after a rename or deletion, IDs can't. | `number` | n/a | yes |
| github\_test\_workflow | The workflow file whose pull request runs may make throwaway test images (test.tf). | `string` | `".github/workflows/devbox-nixos.yml"` | no |
| github\_workflows | The workflow files allowed to act as the builder, and only from github\_branch. | `list(string)` | <pre>[<br/>  ".github/workflows/devbox-nixos.yml"<br/>]</pre> | no |
| labels | Labels for the images bucket. | `map(string)` | `{}` | no |
| name\_prefix | The builder may create and delete only images whose names start with this (devbox-nixos.yml names them so; test images add test-). | `string` | `"devbox-image-"` | no |
| pool\_id | Workload Identity pool ID for GitHub Actions. A deleted pool blocks its ID for 30 days. | `string` | `"github-actions"` | no |
| project\_id | The project the images live in. | `string` | n/a | yes |
| region | Where the images bucket (NixOS image uploads) lives. | `string` | `"us-central1"` | no |

## Outputs

| Name | Description |
|------|-------------|
| images\_bucket | The bucket NixOS image builds are uploaded to before becoming GCE images. |
| service\_account | The builder service account's email. |
| test\_service\_account | The PR test service account's email. |
| test\_workload\_identity\_provider | The PR test provider's full name, for devbox-nixos.yml's google-github-actions/auth. |
| workload\_identity\_provider | The provider's full name, for google-github-actions/auth's workload\_identity\_provider. |
<!-- END_TF_DOCS -->
