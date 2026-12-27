# SSO reads the nodes of whatever cluster the kubeconfig points at. Stubbed, so
# these plans need no cluster and one failed lookup cannot skip the runs after it.
override_data {
  target = data.kubernetes_nodes.platform_gateway_alias
  values = {
    nodes = [
      {
        metadata = [
          {
            annotations      = {}
            generation       = 0
            labels           = {}
            name             = "kind-local-control-plane"
            resource_version = "1"
            uid              = "00000000-0000-0000-0000-000000000000"
          },
        ]
        spec = [
          {
            pod_cidr      = "10.244.0.0/24"
            pod_cidrs     = ["10.244.0.0/24"]
            provider_id   = "kind://docker/kind-local/kind-local-control-plane"
            taints        = []
            unschedulable = false
          },
        ]
        status = [
          {
            addresses = [
              {
                type    = "InternalIP"
                address = "172.18.0.2"
              },
            ]
            allocatable = {}
            capacity    = {}
            conditions  = []
            node_info = [
              {
                architecture              = "arm64"
                boot_id                   = ""
                container_runtime_version = ""
                kernel_version            = ""
                kube_proxy_version        = ""
                kubelet_version           = ""
                machine_id                = ""
                operating_system          = "linux"
                os_image                  = ""
                system_uuid               = ""
              },
            ]
          },
        ]
      },
    ]
  }
}

variables {
  gitea_admin_pwd       = "test-admin-password"
  gitea_member_user_pwd = "test-member-password"
}

run "gitops_render_contract_includes_external_image_refs" {
  command = plan

  variables {
    cni_provider                    = "none"
    enable_hubble                   = false
    enable_argocd                   = true
    enable_gitea                    = true
    enable_sso                      = false
    enable_app_repo_sentiment       = true
    enable_host_local_registry      = true
    prefer_external_workload_images = true
    prefer_external_platform_images = true
    external_workload_image_refs = {
      sentiment-api     = "host.docker.internal:5002/platform/sentiment-api:golden"
      sentiment-auth-ui = "host.docker.internal:5002/platform/sentiment-auth-ui:golden"
    }
    external_platform_image_refs = {
      idp-core     = "host.docker.internal:5002/platform/idp-core:golden"
      platform-mcp = "host.docker.internal:5002/platform/platform-mcp:golden"
      grafana      = "host.docker.internal:5002/platform/grafana-victorialogs:golden"
    }
  }

  assert {
    condition     = local.policies_repo_render_contract.prefer_external_images == true && local.policies_repo_render_contract.external_sentiment_api == "host.docker.internal:5002/platform/sentiment-api:golden"
    error_message = "Expected GitOps render contract to carry external workload image refs"
  }

  assert {
    condition     = local.policies_repo_render_contract.prefer_external_platform == true && local.policies_repo_render_contract.external_platform_idp_core == "host.docker.internal:5002/platform/idp-core:golden"
    error_message = "Expected GitOps render contract to carry external platform image refs"
  }

  assert {
    condition = (
      local.policies_repo_render_contract.argocd_public_host == local.argocd_public_host &&
      local.policies_repo_render_contract.gitea_public_host == local.gitea_public_host &&
      local.policies_repo_render_contract.policies_repo_url_cluster == local.policies_repo_url_cluster
    )
    error_message = "Expected GitOps render contract to carry host render inputs"
  }

  assert {
    condition     = local.policies_repo_render_hash == sha1(jsonencode(local.policies_repo_render_contract))
    error_message = "Expected GitOps render hash to be derived from the render contract"
  }
}

run "actions_runner_enabled" {
  command = plan

  variables {
    cni_provider          = "none"
    enable_hubble         = false
    enable_argocd         = true
    enable_gitea          = true
    enable_sso            = false
    enable_actions_runner = true
  }

  assert {
    condition     = length(kubernetes_namespace_v1.gitea_runner) == 1
    error_message = "Expected kubernetes_namespace_v1.gitea_runner to exist when enable_actions_runner=true"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_gitea_actions_runner) == 1
    error_message = "Expected kubectl_manifest.argocd_app_gitea_actions_runner to exist when enable_actions_runner=true"
  }

  assert {
    condition     = length(regexall("name: gitea-actions-runner", kubectl_manifest.argocd_app_gitea_actions_runner[0].yaml_body)) > 0
    error_message = "Expected Actions runner ArgoCD Application YAML to include the expected name"
  }

  assert {
    condition     = length(kubernetes_secret_v1.argocd_repo_creds_gitea_ssh) == 1
    error_message = "Expected ArgoCD repo-creds secret for Gitea SSH to exist when enable_actions_runner=true"
  }
}

run "policies_enabled" {
  command = plan

  variables {
    cni_provider    = "cilium"
    enable_hubble   = false
    enable_argocd   = true
    enable_gitea    = true
    enable_sso      = false
    enable_policies = true
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_kyverno) == 1
    error_message = "Expected kubectl_manifest.argocd_app_kyverno to exist when enable_policies=true"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_kyverno_policies) == 1
    error_message = "Expected kubectl_manifest.argocd_app_kyverno_policies to exist when enable_policies=true"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_cilium_policies) == 1
    error_message = "Expected kubectl_manifest.argocd_app_cilium_policies to exist when enable_policies=true"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_policy_reporter) == 1
    error_message = "Expected kubectl_manifest.argocd_app_policy_reporter to exist when enable_policies=true"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_kyverno[0].yaml_body, "repoURL: ${local.policies_repo_url_cluster}")
    error_message = "Expected Kyverno ArgoCD Application YAML to load from the policies repo"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_kyverno[0].yaml_body, "targetRevision: main") && strcontains(kubectl_manifest.argocd_app_kyverno[0].yaml_body, "path: ${local.vendored_chart_paths.kyverno}")
    error_message = "Expected Kyverno ArgoCD Application YAML to track the vendored chart on main"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_kyverno[0].yaml_body, "            image:\n              registry: ${local.hardened_image_registry_effective}\n              repository: kyverno\n              tag: 1.18.2-debian13")
    error_message = "Expected Kyverno admission controller image to use the hardened image value path consumed by the chart"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_kyverno[0].yaml_body, "            securityContext:\n              runAsNonRoot: true\n              runAsUser: 65534\n              runAsGroup: 65534")
    error_message = "Expected Kyverno admission controller container security context to pin a numeric non-root user for hardened images"
  }

  assert {
    condition     = contains(local.argocd_gitops_repo_app_names, "kyverno")
    error_message = "Expected kyverno to be included in the Git-backed Argo refresh list when enable_policies=true"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_policy_reporter[0].yaml_body, "repoURL: ${local.policies_repo_url_cluster}")
    error_message = "Expected Policy Reporter ArgoCD Application YAML to load from the policies repo"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_policy_reporter[0].yaml_body, "targetRevision: main") && strcontains(kubectl_manifest.argocd_app_policy_reporter[0].yaml_body, "path: ${local.vendored_chart_paths.policy_reporter}")
    error_message = "Expected Policy Reporter ArgoCD Application YAML to track the vendored chart on main"
  }

  assert {
    condition     = length(kubernetes_secret_v1.argocd_repo_creds_gitea_ssh) == 1
    error_message = "Expected ArgoCD repo-creds secret for Gitea SSH to exist when enable_policies=true"
  }
}

run "policies_enabled_with_cilium_policies_disabled" {
  command = plan

  variables {
    cni_provider           = "cilium"
    enable_hubble          = false
    enable_argocd          = true
    enable_gitea           = true
    enable_sso             = false
    enable_policies        = true
    enable_cilium_policies = false
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_kyverno) == 1
    error_message = "Expected kubectl_manifest.argocd_app_kyverno to exist when enable_policies=true"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_kyverno_policies) == 1
    error_message = "Expected kubectl_manifest.argocd_app_kyverno_policies to exist when enable_policies=true"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_cilium_policies) == 0
    error_message = "Did not expect kubectl_manifest.argocd_app_cilium_policies when enable_cilium_policies=false"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_policy_reporter) == 1
    error_message = "Expected kubectl_manifest.argocd_app_policy_reporter to exist when enable_policies=true"
  }

  assert {
    condition     = !contains(local.argocd_gitops_repo_app_names, "cilium-policies")
    error_message = "Did not expect cilium-policies in the Git-backed Argo refresh list when enable_cilium_policies=false"
  }
}

run "gateway_tls_enabled" {
  command = plan

  variables {
    cni_provider       = "none"
    enable_hubble      = false
    enable_argocd      = true
    enable_gitea       = true
    enable_sso         = false
    enable_gateway_tls = true
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_cert_manager) == 1
    error_message = "Expected kubectl_manifest.argocd_app_cert_manager to exist when enable_gateway_tls=true"
  }

  assert {
    condition     = contains(local.argocd_gitops_repo_app_names, "cert-manager")
    error_message = "Expected the Argo refresh list to name cert-manager when enable_gateway_tls installs it"
  }

  assert {
    condition     = local.policies_repo_render_contract.enable_cert_manager
    error_message = "Expected the render contract to keep the cert-manager child app when enable_gateway_tls=true"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_cert_manager_config) == 1
    error_message = "Expected kubectl_manifest.argocd_app_cert_manager_config to exist when enable_gateway_tls=true"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_cert_manager_config[0].yaml_body, "retry:") && strcontains(kubectl_manifest.argocd_app_cert_manager_config[0].yaml_body, "limit: 20") && strcontains(kubectl_manifest.argocd_app_cert_manager_config[0].yaml_body, "maxDuration: 5m")
    error_message = "Expected cert-manager-config ArgoCD Application YAML to retry through cert-manager webhook startup"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_platform_gateway) == 1
    error_message = "Expected kubectl_manifest.argocd_app_platform_gateway to exist when enable_gateway_tls=true"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_platform_gateway_routes) == 1
    error_message = "Expected kubectl_manifest.argocd_app_platform_gateway_routes to exist when enable_gateway_tls=true"
  }

  assert {
    condition     = length(regexall("DOMAIN: \\\"gitea\\.admin\\.127\\.0\\.0\\.1\\.sslip\\.io\\\"", kubectl_manifest.argocd_app_gitea[0].yaml_body)) > 0
    error_message = "Expected Gitea ArgoCD Application YAML to include a TLS host DOMAIN when enable_gateway_tls=true"
  }

  assert {
    condition     = length(kubernetes_secret_v1.argocd_repo_creds_gitea_ssh) == 1
    error_message = "Expected ArgoCD repo-creds secret for Gitea SSH to exist when enable_gateway_tls=true"
  }
}

# Cilium is the only Gateway API implementation now. This ran with
# cilium_gateway_api = true when that variable still chose between the two; the
# assertions on the nginx-gateway-fabric Application and on the
# platform-gateway-nginx-internal count expression went with the resources the
# retirement deleted.
run "gateway_stack_stays_off_nginx_gateway_fabric" {
  command = plan

  variables {
    cni_provider                  = "none"
    enable_hubble                 = false
    enable_argocd                 = true
    enable_gitea                  = true
    enable_sso                    = false
    enable_gateway_tls            = true
    cilium_kube_proxy_replacement = true
  }

  assert {
    condition     = !contains(local.argocd_gitops_repo_app_names, "nginx-gateway-fabric")
    error_message = "Expected the GitOps app list to omit nginx-gateway-fabric"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_platform_gateway) == 1
    error_message = "Expected the platform Gateway app to remain when Cilium owns Gateway API"
  }

  # Matching the trailing comma made this assertion load-bearing on formatting
  # rather than meaning: `depends_on = [null_resource.check_kind_cluster_health_after_oidc]`
  # carries the dependency, is what `tofu fmt` leaves alone, and contains no
  # comma after the reference, so the old form passed with the dependency in
  # place. Match any reference instead. sso.tf declares the resource as
  # `resource "null_resource" "check_kind_cluster_health_after_oidc"`, which does
  # not contain the dotted address, so only a real reference trips this.
  assert {
    condition     = length(regexall("null_resource\\.check_kind_cluster_health_after_oidc", file("${path.module}/sso.tf"))) == 0
    error_message = "Expected OIDC ClusterRoleBindings to apply even when post-OIDC health is still failing"
  }
}

run "gateway_tls_sso_enabled" {
  command = plan

  variables {
    cni_provider           = "none"
    enable_hubble          = false
    enable_argocd          = true
    enable_gitea           = true
    enable_gateway_tls     = true
    enable_sso             = true
    provision_kind_cluster = true
  }

  assert {
    condition     = length(null_resource.wait_for_platform_gateway_tls) == 1
    error_message = "Expected null_resource.wait_for_platform_gateway_tls to exist when enable_gateway_tls=true and enable_sso=true on kind"
  }
}

run "observability_agent_enabled" {
  command = plan

  variables {
    cni_provider               = "none"
    enable_hubble              = false
    enable_argocd              = true
    enable_gitea               = true
    enable_sso                 = false
    enable_observability_agent = true
    enable_app_of_apps         = true
    gitea_admin_pwd            = "test-admin-password"
    gitea_member_user_pwd      = "test-member-password"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_of_apps) == 1
    error_message = "Expected app-of-apps to manage the OTel collector agent when enable_observability_agent=true"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_of_apps[0].yaml_body, "path: apps/argocd-apps")
    error_message = "Expected app-of-apps to sync the generated Argo CD application directory"
  }

  assert {
    condition = alltrue([
      strcontains(file("${path.module}/apps/argocd-apps/100-otel-collector-agent.application.yaml"), "name: otel-collector-agent"),
      strcontains(file("${path.module}/apps/argocd-apps/100-otel-collector-agent.application.yaml"), "chart: opentelemetry-collector"),
    ])
    error_message = "Expected the GitOps app directory to include the OTel collector agent Application seed"
  }
}

run "prometheus_observability_enabled" {
  command = plan

  variables {
    cni_provider      = "none"
    enable_hubble     = false
    enable_argocd     = true
    enable_gitea      = false
    enable_prometheus = true
    enable_grafana    = true
    enable_sso        = false
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_prometheus) == 1
    error_message = "Expected kubectl_manifest.argocd_app_prometheus to exist when enable_prometheus=true"
  }

  assert {
    condition     = length(regexall("kube-state-metrics:\\n\\s+enabled: true", kubectl_manifest.argocd_app_prometheus[0].yaml_body)) > 0
    error_message = "Expected Prometheus ArgoCD Application YAML to enable kube-state-metrics for launchpad readiness signals"
  }

  assert {
    condition     = length(regexall("prometheus-node-exporter:\\n\\s+enabled: true", kubectl_manifest.argocd_app_prometheus[0].yaml_body)) > 0
    error_message = "Expected Prometheus ArgoCD Application YAML to enable node-exporter for the node dashboards"
  }

  assert {
    condition     = length(regexall("- job_name: argocd-metrics", kubectl_manifest.argocd_app_prometheus[0].yaml_body)) > 0
    error_message = "Expected Prometheus ArgoCD Application YAML to scrape Argo CD metrics"
  }

  assert {
    condition     = length(regexall("alertmanager:\\n\\s+enabled: false", kubectl_manifest.argocd_app_prometheus[0].yaml_body)) > 0
    error_message = "Expected Alertmanager to stay disabled by default when enable_alertmanager is not set"
  }

  assert {
    condition     = length(regexall("serverFiles:\\n\\s+alerting_rules.yml:", kubectl_manifest.argocd_app_prometheus[0].yaml_body)) > 0
    error_message = "Expected starter alert rules to be delivered through serverFiles.alerting_rules.yml"
  }

  assert {
    condition = alltrue([
      for alert_name in [
        "PlatformPodCrashLooping",
        "PlatformDeploymentReplicasUnavailable",
        "PlatformPersistentVolumeClaimFilling",
        "PlatformNodeMemoryPressure",
        "PlatformCertificateExpiringSoon",
      ] : strcontains(kubectl_manifest.argocd_app_prometheus[0].yaml_body, "alert: ${alert_name}")
    ])
    error_message = "Expected Prometheus starter alert rules to include the platform baseline alerts"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_prometheus[0].yaml_body, "runbook_url: \"https://github.com/nickromney/platform/blob/main/kubernetes/kind/docs/runbooks.md#platformpodcrashlooping\"")
    error_message = "Expected starter alerts to point at the kind runbook"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_grafana) == 1
    error_message = "Expected kubectl_manifest.argocd_app_grafana to exist when enable_grafana=true"
  }

  assert {
    condition = one([
      for tile in jsondecode(file("${path.module}/config/platform-launchpad.apps.json")).tiles : tile
      if tile.title == "Keycloak"
      ]).url == "https://keycloak.127.0.0.1.sslip.io/admin/platform/console/#/platform/users" && one([
      for tile in jsondecode(file("${path.module}/config/platform-launchpad.apps.json")).tiles : tile
      if tile.title == "Keycloak"
    ]).expr == "((max(kube_deployment_status_replicas_available{namespace=\"sso\",deployment=\"keycloak\"}) > bool 0) or vector(0))"
    error_message = "Expected Grafana launchpad inventory to link to the Keycloak admin console and track Keycloak readiness"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_grafana[0].yaml_body, "https://keycloak.127.0.0.1.sslip.io/admin/platform/console/#/platform/users") && strcontains(kubectl_manifest.argocd_app_grafana[0].yaml_body, "deployment=\\\"keycloak\\\"") && !strcontains(kubectl_manifest.argocd_app_grafana[0].yaml_body, "deployment=\\\"${format("%s%s", "de", "x")}\\\"")
    error_message = "Expected rendered Grafana launchpad dashboard to link to the Keycloak admin console and track Keycloak readiness"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_otel_collector_prometheus) == 1
    error_message = "Expected kubectl_manifest.argocd_app_otel_collector_prometheus to exist when enable_prometheus=true"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_otel_collector_prometheus[0].yaml_body, "repoURL: ${local.policies_repo_url_cluster}")
    error_message = "Expected Prometheus OTel collector ArgoCD Application YAML to load from the policies repo"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_otel_collector_prometheus[0].yaml_body, "targetRevision: main") && strcontains(kubectl_manifest.argocd_app_otel_collector_prometheus[0].yaml_body, "path: ${local.vendored_chart_paths.opentelemetry_collector}")
    error_message = "Expected Prometheus OTel collector ArgoCD Application YAML to track the vendored chart on main"
  }
}

run "prometheus_alertmanager_enabled" {
  command = plan

  variables {
    cni_provider        = "none"
    enable_hubble       = false
    enable_argocd       = true
    enable_gitea        = false
    enable_prometheus   = true
    enable_alertmanager = true
    enable_grafana      = false
    enable_sso          = false
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_prometheus) == 1
    error_message = "Expected kubectl_manifest.argocd_app_prometheus to exist when enable_prometheus=true"
  }

  assert {
    condition     = length(regexall("alertmanager:\\n\\s+enabled: true", kubectl_manifest.argocd_app_prometheus[0].yaml_body)) > 0
    error_message = "Expected Alertmanager to be enabled when enable_alertmanager=true"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_prometheus[0].yaml_body, "repository: ${local.hardened_image_registry_effective}/alertmanager")
    error_message = "Expected Alertmanager to use the hardened image registry override"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_prometheus[0].yaml_body, "tag: 0.31.1-debian13")
    error_message = "Expected Alertmanager to use the pinned hardened image tag"
  }

  assert {
    condition     = length(regexall("alertmanager:[\\s\\S]*requests:\\n\\s+cpu: 10m\\n\\s+memory: 32Mi[\\s\\S]*limits:\\n\\s+cpu: 40m\\n\\s+memory: 96Mi", kubectl_manifest.argocd_app_prometheus[0].yaml_body)) > 0
    error_message = "Expected Alertmanager to have tight local-kind resource requests and limits"
  }
}

run "victoria_logs_enabled" {
  command = plan

  variables {
    cni_provider         = "none"
    enable_hubble        = false
    enable_argocd        = true
    enable_gitea         = true
    enable_victoria_logs = true
    enable_sso           = false
  }

  assert {
    condition     = length(kubernetes_namespace_v1.observability) == 1
    error_message = "Expected kubernetes_namespace_v1.observability to exist when enable_victoria_logs=true"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_victoria_logs) == 1
    error_message = "Expected kubectl_manifest.argocd_app_victoria_logs to exist when enable_victoria_logs=true"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_victoria_logs[0].yaml_body, "path: ${local.vendored_chart_paths.victoria_logs}")
    error_message = "Expected VictoriaLogs ArgoCD Application YAML to track the vendored chart on main"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_otel_collector_prometheus) == 1
    error_message = "Expected kubectl_manifest.argocd_app_otel_collector_prometheus to exist when enable_victoria_logs=true"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_otel_collector_prometheus[0].yaml_body, "otlphttp/victoria-logs") && strcontains(kubectl_manifest.argocd_app_otel_collector_prometheus[0].yaml_body, "/insert/opentelemetry/v1/logs")
    error_message = "Expected the OTel gateway to fan logs out to VictoriaLogs when enable_victoria_logs=true"
  }
}

run "app_repo_sentiment_enabled" {
  command = plan

  variables {
    cni_provider              = "none"
    enable_hubble             = false
    enable_argocd             = true
    enable_gitea              = true
    enable_sso                = false
    enable_actions_runner     = true
    enable_app_repo_sentiment = true
  }

  assert {
    condition     = length(kubernetes_namespace_v1.dev) == 1
    error_message = "Expected kubernetes_namespace_v1.dev to exist when enable_app_repo_sentiment=true"
  }

  assert {
    condition     = length(kubernetes_namespace_v1.uat) == 1
    error_message = "Expected kubernetes_namespace_v1.uat to exist when enable_app_repo_sentiment=true"
  }

  assert {
    condition     = length(null_resource.sync_gitea_app_repo_sentiment) == 1
    error_message = "Expected null_resource.sync_gitea_app_repo_sentiment to exist when enable_app_repo_sentiment=true"
  }

  assert {
    condition     = length(tls_private_key.app_repo_sentiment) == 1
    error_message = "Expected tls_private_key.app_repo_sentiment to exist when enable_app_repo_sentiment=true"
  }

  assert {
    condition     = length(null_resource.wait_sentiment_images) == 1
    error_message = "Expected null_resource.wait_sentiment_images to exist when enable_app_repo_sentiment=true"
  }
}

run "app_repo_sync_contracts_align" {
  command = plan

  variables {
    cni_provider               = "none"
    enable_hubble              = false
    enable_argocd              = true
    enable_gitea               = true
    enable_sso                 = false
    enable_actions_runner      = true
    enable_app_repo_sentiment  = true
    enable_app_repo_subnetcalc = true
  }

  assert {
    condition = (
      local.app_repo_sync_contracts.sentiment.repo_name == local.sentiment_repo_name &&
      local.app_repo_sync_contracts.sentiment.source_dir == local.sentiment_source_dir &&
      local.app_repo_sync_contracts.sentiment.deploy_key_title == "ci-${local.sentiment_repo_name}-key"
    )
    error_message = "Expected sentiment app repo sync facts to come from the shared app repo sync contract"
  }

  assert {
    condition = (
      local.app_repo_sync_contracts.subnetcalc.repo_name == local.subnetcalc_repo_name &&
      local.app_repo_sync_contracts.subnetcalc.source_dir == local.subnetcalc_source_dir &&
      local.app_repo_sync_contracts.subnetcalc.deploy_key_title == "ci-${local.subnetcalc_repo_name}-key"
    )
    error_message = "Expected subnetcalc app repo sync facts to come from the shared app repo sync contract"
  }

  assert {
    condition = (
      length(local_file.app_repo_sync_contract_sentiment) == 1 &&
      jsondecode(local_file.app_repo_sync_contract_sentiment[0].content).repo_name == local.sentiment_repo_name &&
      jsondecode(local_file.app_repo_sync_contract_subnetcalc[0].content).repo_name == local.subnetcalc_repo_name
    )
    error_message = "Expected Terraform to emit app repo sync contract JSON files for enabled app repos"
  }
}

run "app_repo_subnetcalc_enabled" {
  command = plan

  variables {
    cni_provider               = "none"
    enable_hubble              = false
    enable_argocd              = true
    enable_gitea               = true
    enable_sso                 = false
    enable_actions_runner      = true
    enable_app_repo_subnetcalc = true
  }

  assert {
    condition     = length(kubernetes_namespace_v1.apim) == 1
    error_message = "Expected kubernetes_namespace_v1.apim to exist when enable_app_repo_subnetcalc=true"
  }

  assert {
    condition     = length(null_resource.sync_gitea_app_repo_subnetcalc) == 1
    error_message = "Expected null_resource.sync_gitea_app_repo_subnetcalc to exist when enable_app_repo_subnetcalc=true"
  }

  assert {
    condition     = length(tls_private_key.app_repo_subnetcalc) == 1
    error_message = "Expected tls_private_key.app_repo_subnetcalc to exist when enable_app_repo_subnetcalc=true"
  }

  assert {
    condition     = length(null_resource.wait_subnetcalc_images) == 1
    error_message = "Expected null_resource.wait_subnetcalc_images to exist when enable_app_repo_subnetcalc=true"
  }
}

run "review_environment_contract_aligns_substrate_and_branch_workflow" {
  command = plan

  variables {
    cni_provider          = "none"
    enable_hubble         = false
    enable_argocd         = true
    enable_gitea          = true
    enable_sso            = false
    enable_gateway_tls    = true
    enable_actions_runner = true
  }

  assert {
    condition = (
      length(kubernetes_namespace_v1.review) == 1 &&
      kubernetes_namespace_v1.review[0].metadata[0].name == local.review_environment_contract.namespace
    )
    error_message = "Expected review namespace to match the review environment contract"
  }

  assert {
    condition     = contains(keys(kubernetes_secret_v1.gitea_registry_creds), local.review_environment_contract.namespace)
    error_message = "Expected gitea-registry-creds to be created in the review namespace"
  }

  assert {
    condition     = strcontains(file("${path.module}/apps/cert-manager-config/platform-gateway-cert.yaml"), "- '${local.review_environment_contract.wildcard_certificate_san}'")
    error_message = "Expected platform gateway certificate SAN coverage for review environment wildcard hostnames"
  }

  assert {
    condition = alltrue([
      for label in local.review_environment_contract.runner_labels :
      strcontains(file("${path.module}/apps/gitea-actions-runner/configmap.yaml"), "- \"${label}\"") &&
      strcontains(file("${path.module}/../../templates/platform-service/content/.gitea/workflows/review-environment.yaml"), label)
    ])
    error_message = "Expected runner labels to stay aligned with the scaffolded review workflow"
  }

  assert {
    condition = (
      strcontains(file("${path.module}/../../templates/platform-service/content/.gitea/workflows/review-environment.yaml"), "branches-ignore:\n      - ${local.review_environment_contract.main_branch}") &&
      strcontains(file("${path.module}/../../templates/platform-service/content/.gitea/workflows/review-environment.yaml"), "delete:") &&
      strcontains(file("${path.module}/../../templates/platform-service/content/.gitea/workflows/review-environment.yaml"), "REVIEW_NAMESPACE: ${local.review_environment_contract.namespace}") &&
      strcontains(file("${path.module}/../../templates/platform-service/content/.gitea/workflows/review-environment.yaml"), "gitea-registry-creds") &&
      strcontains(file("${path.module}/../../templates/platform-service/content/.gitea/workflows/review-environment.yaml"), ".review.127.0.0.1.sslip.io")
    )
    error_message = "Expected branch review workflow dispatch, namespace, registry secret, and host contract to stay aligned"
  }
}
