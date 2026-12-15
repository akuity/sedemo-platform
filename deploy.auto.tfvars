# The deploy pin as OpenTofu/Terraform variables: what a Spacelift-style stack
# would read. The promotion copies this file to the rendered branch next to
# deploy.yaml and fills it with hcl-update; converge.yml still reads
# deploy.yaml. Every key must exist here so the rendered file keeps one shape.
stage         = "dev"
vm_count      = 1
app_version   = "50-blue"
artifact      = "ghcr.io/akuity/sedemo-monorepo-rollouts-app:50-blue"
base_template = "ubuntu-2404-base-202612151623"
freight       = "a555789609a6e20c3c784d007d07cf54694e635f"
chart_commit  = "3aa04b678dd319fd002549b13146131790ed8081"
