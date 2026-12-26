# image-builder

Who builds the devbox image (`scripts/devbox-image`): one GitHub Actions
workflow file, on one branch of one repository (by ID), through Workload
Identity Federation, with no key anywhere. It acts as the `devbox-image-builder`
service account, whose custom role covers making a VM, reading its guest
attributes and serial console, and turning its disk into an image. An IAM
condition limits that to instances, disks and images named `devbox-image-*`,
so it can't touch the devbox or its data disk. The build VM runs with no
service account.

See [`../workspace/README.md`](../workspace/README.md#the-image).

<!-- BEGIN_TF_DOCS -->
<!-- END_TF_DOCS -->
