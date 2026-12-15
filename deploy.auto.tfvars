# The deploy pin as OpenTofu/Terraform variables: what a Spacelift-style stack
# would read. The promotion copies this file to the rendered branch next to
# deploy.yaml and fills it with hcl-update; converge.yml still reads
# deploy.yaml. Every key must exist here so the rendered file keeps one shape.
stage         = "prod"
vm_count      = 2
app_version   = "50-blue"
artifact      = "ghcr.io/akuity/sedemo-monorepo-rollouts-app:50-blue"
base_template = "ubuntu-2404-base-202610131613"
freight       = "9c290a3a04ffb3562e61193a58ad3e651e296141"
chart_commit  = "082361324f13d11050b7c1f13d420c5f9473fd3f"
