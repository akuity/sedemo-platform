# The deploy pin as OpenTofu/Terraform variables: what a Spacelift-style stack
# would read. The promotion copies this file to the rendered branch next to
# deploy.yaml and fills it with hcl-update; aws-converge.yml still reads
# deploy.yaml. Every key must exist here so the rendered file keeps one shape.
stage         = "prod-east"
vm_count      = 1
app_version   = ""
artifact      = ""
base_template = ""
ami_id        = ""
freight       = ""
chart_commit  = ""
