# Some components are installed because another toggle needs them. Every place
# that tells a script what is installed must say so too: sync-gitea.sh and
# sync-gitea-policies.sh prune what these outputs call off. In the fast tier
# because a wrong value here removes a running component on the next sync.

# The gateway plans look up the cluster's nodes; none of these runs needs one.
override_data {
  target = data.kubernetes_nodes.platform_gateway_alias
  values = {
    nodes = [{
      metadata = []
      spec     = []
      status = [{
        addresses   = [{ type = "InternalIP", address = "172.18.0.2" }]
        allocatable = {}
        capacity    = {}
        conditions  = []
        node_info   = []
      }]
    }]
  }
}

variables {
  cni_provider          = "none"
  enable_hubble         = false
  enable_argocd         = true
  enable_gitea          = true
  enable_app_of_apps    = true
  gitea_admin_pwd       = "test-admin-password"
  gitea_member_user_pwd = "test-member-password"
}

run "gateway_tls_brings_cert_manager" {
  command = plan

  variables {
    enable_gateway_tls  = true
    enable_cert_manager = false
  }

  assert {
    condition     = contains(local.argocd_gitops_repo_app_names, "cert-manager")
    error_message = "The Argo refresh list must name cert-manager when gateway TLS installs it"
  }

  assert {
    condition     = local.policies_repo_render_contract.enable_cert_manager
    error_message = "The render contract must keep cert-manager when gateway TLS installs it"
  }

  assert {
    condition     = local.operator_facts.enable_cert_manager
    error_message = "The operator facts must report cert-manager when gateway TLS installs it"
  }
}

run "gateway_tls_installs_cert_manager_without_app_of_apps" {
  command = plan

  variables {
    enable_app_of_apps  = false
    enable_gateway_tls  = true
    enable_cert_manager = false
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_cert_manager) == 1 && length(kubectl_manifest.namespace_cert_manager) == 1
    error_message = "Terraform must install cert-manager itself when app-of-apps is off"
  }
}

run "cert_manager_alone_is_reported" {
  command = plan

  variables {
    enable_gateway_tls  = false
    enable_cert_manager = true
  }

  assert {
    condition     = contains(local.argocd_gitops_repo_app_names, "cert-manager") && local.policies_repo_render_contract.enable_cert_manager && local.operator_facts.enable_cert_manager
    error_message = "cert-manager's own toggle must reach the refresh list, the render contract and the operator facts"
  }
}

run "nothing_needs_the_optional_components" {
  command = plan

  assert {
    condition = !anytrue([
      contains(local.argocd_gitops_repo_app_names, "cert-manager"),
      local.policies_repo_render_contract.enable_cert_manager,
      local.operator_facts.enable_cert_manager,
      local.operator_facts.enable_otel_gateway,
      local.operator_facts.enable_apim_simulator,
    ])
    error_message = "Components nothing asks for must be reported as off"
  }

  assert {
    condition     = length(kubernetes_namespace_v1.observability) == 0 && !contains(local.registry_secret_namespaces_effective, "mcp")
    error_message = "Nothing needs the observability or mcp namespace, so neither must be prepared"
  }
}

run "dependants_bring_the_collector_and_apim" {
  command = plan

  variables {
    enable_victoria_logs       = true
    enable_app_repo_subnetcalc = true
    enable_actions_runner      = true
  }

  assert {
    condition     = local.operator_facts.enable_otel_gateway && contains(local.argocd_gitops_repo_app_names, "otel-collector-prometheus")
    error_message = "VictoriaLogs needs the gateway collector, so it must be reported as on"
  }

  assert {
    condition     = local.operator_facts.enable_apim_simulator && local.policies_repo_render_contract.enable_apim_simulator
    error_message = "subnetcalc needs APIM, so it must be reported as on"
  }
}

# tests/component-rules.bats checks the rules for every combination of toggles.
# These runs check that the stack acts on the answers.
run "prometheus_brings_the_collector_and_its_namespace" {
  command = plan

  variables {
    enable_prometheus = true
  }

  assert {
    condition     = local.operator_facts.enable_otel_gateway && contains(local.argocd_gitops_repo_app_names, "otel-collector-prometheus")
    error_message = "Prometheus needs the gateway collector, so it must be reported as on"
  }

  assert {
    condition     = length(kubernetes_namespace_v1.observability) == 1
    error_message = "Prometheus needs the observability namespace"
  }
}

run "the_node_agent_alone_brings_only_the_namespace" {
  command = plan

  variables {
    enable_observability_agent = true
  }

  assert {
    condition     = length(kubernetes_namespace_v1.observability) == 1 && !local.operator_facts.enable_otel_gateway
    error_message = "The node agent needs the observability namespace and not the gateway collector"
  }
}

run "sign_in_with_a_gateway_brings_the_mcp_apps" {
  command = plan

  variables {
    enable_sso                     = true
    enable_gateway_tls             = true
    enable_agentgateway_ai_gateway = true
  }

  assert {
    condition     = contains(local.registry_secret_namespaces_effective, "mcp") && contains(local.argocd_gitops_repo_app_names, "mcp")
    error_message = "Sign-in and the AI gateway together install the MCP apps"
  }
}

run "the_records_say_which_cluster_they_are_for" {
  command = plan

  variables {
    cluster_name               = "limavm-k3s"
    runtime_artifact_scope     = "lima"
    platform_admin_base_domain = " Ops.Example.Test "
  }

  assert {
    condition = alltrue([
      for record in [local.operator_facts, local.policies_repo_render_contract] :
      record.cluster_name == "limavm-k3s" && record.target == "lima"
    ])
    error_message = "The facts and the contract must name their target and cluster, or a sync cannot tell them apart"
  }

  assert {
    condition     = local.policies_repo_render_contract.schema_version == 2 && local.policies_repo_render_contract.platform_admin_base_domain == "ops.example.test"
    error_message = "The contract must carry its version and the admin domain as configured"
  }
}

run "an_unset_admin_domain_is_published_as_unset" {
  command = plan

  assert {
    condition     = local.policies_repo_render_contract.platform_admin_base_domain == "" && startswith(local.policies_repo_render_contract.argocd_public_host, "argocd.admin.")
    error_message = "The contract publishes the hosts Terraform settled on, and the admin domain only when one is configured"
  }
}

run "uat_apps_off_drops_the_uat_app" {
  command = plan

  variables {
    enable_app_repo_sentiment = true
    enable_actions_runner     = true
    enable_uat_apps           = false
    enable_app_of_apps        = false
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_uat) == 0 && !contains(local.argocd_gitops_repo_app_names, "uat")
    error_message = "enable_uat_apps=false must leave the uat app out, whoever manages the apps"
  }

  assert {
    condition     = length(kubectl_manifest.argocd_app_dev) == 1
    error_message = "enable_uat_apps=false must not touch the dev app"
  }
}
