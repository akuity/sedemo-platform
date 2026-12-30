# The deploy pin as OpenTofu/Terraform variables: what a Spacelift-style stack
# would read. The promotion copies this file to the rendered branch next to
# deploy.yaml and fills it with hcl-update; aws-converge.yml still reads
# deploy.yaml. Every key must exist here so the rendered file keeps one shape.
stage         = "prod-east"
vm_count      = 1
app_version   = "53-purple"
artifact      = "ghcr.io/akuity/sedemo-monorepo-rollouts-app:53-purple"
base_template = "ubuntu-2404-arm64-base-202612300156"
ami_id        = "ami-0b6bcf329fa983a1d"
freight       = "23ea7f31042dad29dbb8906199348dc949d8ccf8"
chart_commit  = "932123caad7ae50dada6b5b126713edd4963ba57"
