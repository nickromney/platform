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

run "headlamp_enabled" {
  command = plan

  variables {
    cni_provider    = "none"
    enable_hubble   = false
    enable_argocd   = true
    enable_gitea    = false
    enable_sso      = false
    enable_headlamp = true
    sso_provider    = "keycloak"
  }

  assert {
    condition     = length(kubernetes_namespace_v1.headlamp) == 1
    error_message = "Expected kubernetes_namespace_v1.headlamp to exist when enable_headlamp=true"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_headlamp) == 1
    error_message = "Expected kubectl_manifest.argocd_app_headlamp to exist when enable_headlamp=true"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_headlamp[0].yaml_body, "repoURL: ${local.policies_repo_url_cluster}")
    error_message = "Expected Headlamp ArgoCD Application YAML to load from the policies repo"
  }

  assert {
    condition     = strcontains(kubectl_manifest.argocd_app_headlamp[0].yaml_body, "targetRevision: main") && strcontains(kubectl_manifest.argocd_app_headlamp[0].yaml_body, "path: ${local.vendored_chart_paths.headlamp}")
    error_message = "Expected Headlamp ArgoCD Application YAML to track the vendored chart on main"
  }

  assert {
    condition     = local.headlamp_config.watchPlugins == false
    error_message = "Expected local Headlamp to avoid live plugin watching on laptop clusters"
  }

  assert {
    condition     = try(local.headlamp_values.resources.requests.cpu, "") == "100m" && try(local.headlamp_values.resources.requests.memory, "") == "128Mi"
    error_message = "Expected local Headlamp to have non-BestEffort CPU and memory requests"
  }

  assert {
    condition     = try(local.headlamp_values.resources.limits.cpu, "") == "500m" && try(local.headlamp_values.resources.limits.memory, "") == "256Mi"
    error_message = "Expected local Headlamp to have bounded CPU and memory limits"
  }
}

run "headlamp_sso_uses_selected_oidc_provider" {
  command = plan

  variables {
    cni_provider          = "none"
    enable_hubble         = false
    enable_argocd         = true
    enable_gitea          = true
    enable_gateway_tls    = true
    enable_sso            = true
    enable_headlamp       = true
    sso_provider          = "keycloak"
    gitea_admin_pwd       = "test-admin-password"
    gitea_member_user_pwd = "test-demo-password"
  }

  assert {
    condition     = local.headlamp_config.oidc.issuerURL == "https://keycloak.127.0.0.1.sslip.io/realms/platform"
    error_message = "Expected Headlamp OIDC issuerURL to follow the selected Keycloak provider"
  }

  assert {
    condition     = contains(local.headlamp_config.extraArgs, "-oidc-ca-file=/headlamp-ca/ca.crt")
    error_message = "Expected Headlamp to trust the mkcert CA for local OIDC"
  }
}
