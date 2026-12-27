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

run "registry_secret_namespaces_explicit" {
  command = plan

  variables {
    enable_gitea = true

    registry_secret_namespaces = ["team-a", "team-b"]
    gitea_registry_host        = "localhost:30090"
    gitea_admin_username       = "gitea-admin"
    gitea_admin_pwd            = "test-admin-password"
  }

  assert {
    condition     = length(kubernetes_secret_v1.gitea_registry_creds) == 3
    error_message = "Expected 3 gitea_registry_creds secrets when registry_secret_namespaces has 2 entries and review environments are enabled"
  }

  assert {
    condition     = contains(keys(kubernetes_secret_v1.gitea_registry_creds), "review")
    error_message = "Expected explicit registry_secret_namespaces to still include the managed review namespace secret"
  }

  assert {
    condition     = alltrue([for ns, s in kubernetes_secret_v1.gitea_registry_creds : s.metadata[0].namespace == ns && s.metadata[0].name == "gitea-registry-creds"])
    error_message = "Expected each gitea_registry_creds secret to be created in its corresponding namespace"
  }

  assert {
    condition = alltrue([
      for _, s in kubernetes_secret_v1.gitea_registry_creds :
      jsondecode(s.data[".dockerconfigjson"]).auths[var.gitea_registry_host].username == var.gitea_admin_username
    ])
    error_message = "Expected each dockerconfigjson to include auths for gitea_registry_host using gitea_admin_username"
  }
}

run "registry_secret_namespaces_auto_from_app_repos" {
  command = plan

  variables {
    enable_argocd              = true
    enable_gitea               = true
    enable_gateway_tls         = true
    enable_sso                 = true
    enable_actions_runner      = true
    enable_app_repo_sentiment  = true
    enable_app_repo_subnetcalc = true

    registry_secret_namespaces = []
    gitea_admin_pwd            = "test-admin-password"
  }

  assert {
    condition     = contains(keys(kubernetes_secret_v1.gitea_registry_creds), "dev")
    error_message = "Expected gitea_registry_creds to be created for dev when app repos are enabled"
  }

  assert {
    condition     = contains(keys(kubernetes_secret_v1.gitea_registry_creds), "uat")
    error_message = "Expected gitea_registry_creds to be created for uat when app repos are enabled"
  }

  assert {
    condition     = contains(keys(kubernetes_secret_v1.gitea_registry_creds), "apim")
    error_message = "Expected gitea_registry_creds to be created for apim when subnetcalc repo is enabled"
  }

  assert {
    condition     = contains(keys(kubernetes_secret_v1.gitea_registry_creds), "mcp")
    error_message = "Expected gitea_registry_creds to be created for mcp when subnetcalc repo is enabled"
  }

  assert {
    condition     = contains(keys(kubernetes_secret_v1.gitea_registry_creds), "review")
    error_message = "Expected gitea_registry_creds to be created for review when review environments are enabled"
  }

  assert {
    condition     = length(kubernetes_secret_v1.gitea_registry_creds) == 5
    error_message = "Expected exactly 5 auto-created registry secrets (dev, uat, apim, mcp, review)"
  }
}

run "registry_secret_namespaces_auto_includes_review_without_runner" {
  command = plan

  variables {
    enable_argocd         = true
    enable_gitea          = true
    enable_actions_runner = false

    registry_secret_namespaces = []
    gitea_admin_pwd            = "test-admin-password"
  }

  assert {
    condition     = contains(keys(kubernetes_secret_v1.gitea_registry_creds), "review")
    error_message = "Expected gitea_registry_creds to be created for review even when the actions runner is disabled"
  }
}
