# The deploy pin as OpenTofu/Terraform variables: what a Spacelift-style stack
# would read. The promotion copies this file to the rendered branch next to
# deploy.yaml and fills it with hcl-update; converge.yml still reads
# deploy.yaml. Every key must exist here so the rendered file keeps one shape.
stage         = "dev"
vm_count      = 1
app_version   = "50-blue"
artifact      = "ghcr.io/akuity/sedemo-monorepo-rollouts-app:50-blue"
base_template = "ubuntu-2404-base-202610131613"
freight       = "99b1ac9ade4fee12c935a6ad9ca5c9132338b666"
chart_commit  = "932123caad7ae50dada6b5b126713edd4963ba57"
