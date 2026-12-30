# The deploy pin as OpenTofu/Terraform variables: what a Spacelift-style stack
# would read. The promotion copies this file to the rendered branch next to
# deploy.yaml and fills it with hcl-update; aws-converge.yml still reads
# deploy.yaml. Every key must exist here so the rendered file keeps one shape.
stage         = "dev"
vm_count      = 1
app_version   = "53-purple"
artifact      = "ghcr.io/akuity/sedemo-monorepo-rollouts-app:53-purple"
base_template = "ubuntu-2404-arm64-base-202612300156"
ami_id        = "ami-0b6bcf329fa983a1d"
freight       = "bc8732fa2298c74a8379498c0c2c9d43e6138ec9"
chart_commit  = "ae364882c5fbe11dc77e573e5d1e9fc1db0036f6"
