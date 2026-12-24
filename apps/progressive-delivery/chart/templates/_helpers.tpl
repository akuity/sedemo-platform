{{- define "pd.host" -}}
{{ .Values.hostPrefix }}-{{ .Values.stage }}.{{ .Values.rootDomain }}
{{- end }}

{{/* Pod template shared by the Deployment and the Rollout. */}}
{{- define "pd.podTemplate" -}}
metadata:
  labels:
    app: rollouts-app
spec:
  containers:
  - name: rollouts-app
    image: "{{ .Values.image.repository }}:{{ .Values.image.tag }}"
    imagePullPolicy: IfNotPresent
    ports:
    - containerPort: 8080
    env:
    - name: STAGE
      value: {{ .Values.stage | quote }}
    - name: SEMVER
      value: {{ .Values.release.id | quote }}
    - name: NAMESPACE
      valueFrom:
        fieldRef:
          fieldPath: metadata.namespace
    readinessProbe:
      httpGet:
        path: /env
        port: 8080
      periodSeconds: 3
    resources:
      requests:
        cpu: 25m
        memory: 64Mi
      limits:
        memory: 128Mi
{{- end }}
