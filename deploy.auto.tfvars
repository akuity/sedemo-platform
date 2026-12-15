# The deploy pin as OpenTofu/Terraform variables: what a Spacelift-style stack
# would read. The promotion copies this file to the rendered branch next to
# deploy.yaml and fills it with hcl-update; converge.yml still reads
# deploy.yaml. Every key must exist here so the rendered file keeps one shape.
stage         = "dev"
vm_count      = 1
app_version   = "50-blue"
artifact      = "ghcr.io/akuity/sedemo-monorepo-rollouts-app:50-blue"
base_template = "ubuntu-2404-base-202612151623"
freight       = "44f60250e27d346b93c8753da17f8b8162312dd9"
chart_commit  = "932123caad7ae50dada6b5b126713edd4963ba57"
