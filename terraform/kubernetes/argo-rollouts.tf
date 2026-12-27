resource "kubernetes_namespace_v1" "argo_rollouts" {
  count = var.enable_progressive_delivery ? 1 : 0

  metadata {
    name = "argo-rollouts"
    annotations = {
      "argocd.argoproj.io/sync-wave" = "86"
    }
    labels = {
      "app.kubernetes.io/name"                             = "argo-rollouts"
      "app.kubernetes.io/managed-by"                       = "terraform"
      "platform.publiccloudexperiments.net/namespace-role" = "platform"
      "kyverno.io/isolate"                                 = "true"
    }
  }

  lifecycle {
    ignore_changes = [
      metadata[0].annotations["argocd.argoproj.io/tracking-id"],
    ]
  }

  depends_on = [
    terraform_data.kind_cluster,
    null_resource.ensure_kind_kubeconfig,
  ]
}

resource "kubectl_manifest" "argocd_app_argo_rollouts" {
  count = var.enable_progressive_delivery && var.enable_argocd && !var.enable_app_of_apps ? 1 : 0

  yaml_body = <<__YAML__
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: argo-rollouts
  namespace: ${var.argocd_namespace}
  annotations:
    argocd.argoproj.io/sync-wave: "86"
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  destination:
    namespace: ${kubernetes_namespace_v1.argo_rollouts[0].metadata[0].name}
    server: https://kubernetes.default.svc
  source:
    repoURL: ${local.policies_repo_url_cluster}
    targetRevision: main
    path: ${local.vendored_chart_paths.argo_rollouts}
    helm:
      releaseName: argo-rollouts
      values: |
        controller:
          image:
            registry: quay.io
            repository: argoproj/argo-rollouts
            tag: v1.11.0
          initContainers:
            - name: install-gatewayapi-plugin
              image: ${local.argo_rollouts_gatewayapi_plugin_image_effective}
              imagePullPolicy: IfNotPresent
              command:
                - /bin/sh
                - -c
              args:
                - cp /plugins/gatewayapi-plugin /plugins-target/gatewayapi-plugin && chmod 0755 /plugins-target/gatewayapi-plugin
              securityContext:
                runAsNonRoot: true
                runAsUser: 65532
                runAsGroup: 65532
                allowPrivilegeEscalation: false
                capabilities:
                  drop:
                    - ALL
                seccompProfile:
                  type: RuntimeDefault
              volumeMounts:
                - name: trafficrouter-plugins
                  mountPath: /plugins-target
          volumeMounts:
            - name: trafficrouter-plugins
              mountPath: /var/run/argo-rollouts/plugins
          volumes:
            - name: trafficrouter-plugins
              emptyDir: {}
          trafficRouterPlugins:
            - name: argoproj-labs/gatewayAPI
              location: file:///var/run/argo-rollouts/plugins/gatewayapi-plugin
        dashboard:
          enabled: true
  ignoreDifferences:
    - group: apiextensions.k8s.io
      kind: CustomResourceDefinition
      jsonPointers:
        - /spec/preserveUnknownFields
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true
      - SkipDryRunOnMissingResource=true
      - RespectIgnoreDifferences=true
__YAML__

  wait              = true
  validate_schema   = false
  force_conflicts   = false
  server_side_apply = false

  depends_on = [
    helm_release.argocd,
    kubernetes_secret_v1.argocd_repo_policies,
    null_resource.sync_gitea_policies_repo,
    null_resource.argocd_repo_server_restart,
    kubernetes_namespace_v1.argo_rollouts,
  ]
}
