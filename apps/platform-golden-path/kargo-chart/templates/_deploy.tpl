{{/*
goldenPath.deployMethod: "argocd" (default) or "github-actions", from the
tenant's deploy.method.
*/}}
{{- define "goldenPath.deployMethod" -}}
{{- (.Values.deploy | default dict).method | default "argocd" -}}
{{- end -}}

{{/*
goldenPath.ghaDeploy: deploy a stage by running the tenant's GitHub Actions
workflow and waiting for it to succeed. For tenants with
deploy.method: github-actions. Args: dict "root" "stage".
The workflow gets two inputs: environment (the stage name) and version (the
image tag). Kargo decides when it runs; the workflow decides how to deploy.
*/}}
{{- define "goldenPath.ghaDeploy" -}}
{{- $v := .root.Values -}}
{{- $g := $v.deploy.githubActions -}}
- uses: gha-dispatch-workflow
  as: deploy
  config:
    repoURL: {{ $g.repo }}
    workflowFile: {{ $g.workflow }}
    ref: {{ $g.ref | default "main" }}
    inputs:
      environment: {{ .stage }}
      version: {{ printf "${{ imageFrom('%s').Tag }}" $v.image.repository | quote }}
- uses: gha-wait-for-workflow
  as: deploy-finished
  config:
    repoURL: {{ $g.repo }}
    runID: {{ `${{ outputs['deploy'].runID }}` }}
    expectedConclusion: success
{{- end -}}

{{/*
goldenPath.commitAuthor: the author and local signing key for Kargo's commits. Goes
on the git-clone step that checks out ./out, because git-commit takes its author from
the clone. github-push swaps this for the GitHub App's name and GitHub's signature.
If the secret doesn't exist yet, sharedSecret() returns nothing and commits go
through unsigned.
*/}}
{{- define "goldenPath.commitAuthor" -}}
{{- $a := (.Files.Get "platform-controls.yaml" | fromYaml).commitSigning -}}
author:
  name: {{ $a.name }}
  email: {{ $a.email }}
  signingKey: {{ printf "${{ sharedSecret('%s').signingKey }}" $a.secret }}
{{- end -}}
