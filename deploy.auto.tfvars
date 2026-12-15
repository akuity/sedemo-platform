# The deploy pin as OpenTofu/Terraform variables: what a Spacelift-style stack
# would read. The promotion copies this file to the rendered branch next to
# deploy.yaml and fills it with hcl-update; converge.yml still reads
# deploy.yaml. Every key must exist here so the rendered file keeps one shape.
stage         = "dev"
vm_count      = 1
app_version   = "50-blue"
artifact      = "ghcr.io/akuity/sedemo-monorepo-rollouts-app:50-blue"
base_template = "ubuntu-2404-base-202612151623"
freight       = "4f80afcd19c86b3a0f50c17b3a04d6c568c59918"
chart_commit  = "ae364882c5fbe11dc77e573e5d1e9fc1db0036f6"
