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

run "cilium_enabled" {
  command = plan

  variables {
    cni_provider  = "cilium"
    enable_hubble = false
    enable_argocd = false
    enable_gitea  = false

    cilium_version = "1.19.1"
  }

  assert {
    condition     = length(helm_release.cilium) == 1
    error_message = "Expected helm_release.cilium to exist when enable_cilium=true"
  }

  assert {
    condition     = helm_release.cilium[0].version == var.cilium_version
    error_message = "Expected helm_release.cilium version to match var.cilium_version"
  }
}

run "argocd_enabled" {
  command = plan

  variables {
    cni_provider  = "cilium"
    enable_hubble = true
    enable_argocd = true
    enable_gitea  = false

    argocd_chart_version    = "9.4.1"
    argocd_namespace        = "argocd"
    argocd_server_node_port = 30080
  }

  assert {
    condition     = length(kubernetes_namespace_v1.argocd) == 1
    error_message = "Expected kubernetes_namespace_v1.argocd to exist when enable_argocd=true"
  }

  assert {
    condition     = length(helm_release.argocd) == 1
    error_message = "Expected helm_release.argocd to exist when enable_argocd=true"
  }

  assert {
    condition     = helm_release.argocd[0].version == var.argocd_chart_version
    error_message = "Expected helm_release.argocd version to match var.argocd_chart_version"
  }

  assert {
    condition     = local.argocd_values[format("%s%s", "de", "x")].enabled == false
    error_message = "Expected Argo CD bundled identity service to stay disabled in the local platform stack"
  }
}

run "gitea_enabled" {
  command = plan

  variables {
    cni_provider  = "cilium"
    enable_hubble = true
    enable_argocd = true
    enable_gitea  = true

    gitea_chart_version  = "12.5.0"
    gitea_http_node_port = 30090
    gitea_ssh_node_port  = 30022
    gitea_admin_pwd      = "test-admin-password"
  }

  assert {
    condition     = length(kubernetes_namespace_v1.gitea) == 1
    error_message = "Expected kubernetes_namespace_v1.gitea to exist when enable_gitea=true"
  }

  assert {
    condition     = length(kubernetes_secret_v1.gitea_admin) == 1
    error_message = "Expected kubernetes_secret_v1.gitea_admin to exist when enable_gitea=true"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_gitea) == 1
    error_message = "Expected kubectl_manifest.argocd_app_gitea to exist when enable_gitea=true"
  }

  assert {
    condition     = length(regexall("targetRevision: ${var.gitea_chart_version}", kubectl_manifest.argocd_app_gitea[0].yaml_body)) > 0
    error_message = "Expected Gitea ArgoCD Application YAML to include targetRevision matching var.gitea_chart_version"
  }
}

run "sso_enabled" {
  command = plan

  variables {
    cni_provider       = "cilium"
    enable_hubble      = true
    enable_argocd      = true
    enable_gitea       = true
    enable_gateway_tls = true
    enable_headlamp    = true
    enable_sso         = true
    sso_provider       = "keycloak"
    gitea_admin_pwd    = "test-admin-password"

    oauth2_proxy_chart_version = "10.1.4"

    platform_gateway_routes_path = "apps/platform-gateway-routes-sso"
  }

  assert {
    condition     = length(kubernetes_namespace_v1.sso) == 1
    error_message = "Expected kubernetes_namespace_v1.sso to exist when enable_sso=true"
  }

  assert {
    condition     = length(kubernetes_secret_v1.oauth2_proxy_oidc) == 1
    error_message = "Expected kubernetes_secret_v1.oauth2_proxy_oidc to exist when enable_sso=true"
  }

  assert {
    condition     = length(kubectl_manifest.keycloak) == 1
    error_message = "Expected Keycloak direct manifests when enable_sso=true and sso_provider=keycloak"
  }

  assert {
    condition     = contains(keys(kubectl_manifest.argocd_app_oauth2_proxy_admin), "argocd")
    error_message = "Expected the argocd admin oauth2-proxy Application to exist when enable_sso=true"
  }

  assert {
    condition     = !contains(local.argocd_gitops_repo_app_names, format("%s%s", "de", "x"))
    error_message = "Did not expect the retired identity provider in the Git-backed Argo refresh list for the Keycloak SSO path"
  }

  assert {
    condition = alltrue([
      strcontains(kubectl_manifest.argocd_app_oauth2_proxy_admin["hubble"].yaml_body, "allowed-group: platform-admins"),
      !strcontains(kubectl_manifest.argocd_app_oauth2_proxy_admin["hubble"].yaml_body, "email-domain: \"admin.test\""),
    ])
    error_message = "Expected optional admin SSO proxies to use Keycloak org groups rather than admin email-domain shortcuts"
  }

  assert {
    condition     = contains(local.argocd_gitops_repo_app_names, "oauth2-proxy-argocd")
    error_message = "Expected oauth2-proxy-argocd to be included in the Git-backed Argo refresh list when enable_sso=true"
  }

  assert {
    condition     = contains(local.argocd_gitops_repo_app_names, "headlamp")
    error_message = "Expected headlamp to be included in the Git-backed Argo refresh list when enable_headlamp=true"
  }

  assert {
    condition     = length(regexall("path: ${var.platform_gateway_routes_path}", kubectl_manifest.argocd_app_platform_gateway_routes[0].yaml_body)) > 0
    error_message = "Expected platform-gateway-routes Application YAML to include path matching var.platform_gateway_routes_path"
  }

  assert {
    condition     = length(kubectl_manifest.gateway_bootstrap_crds) > 0
    error_message = "Expected Terraform to bootstrap gateway CRDs when enable_gateway_tls=true"
  }

  assert {
    condition     = !contains(local.argocd_gitops_repo_app_names, "nginx-gateway-fabric-crds")
    error_message = "Did not expect nginx-gateway-fabric-crds in the direct GitOps app list after moving CRD ownership to Terraform"
  }
}
