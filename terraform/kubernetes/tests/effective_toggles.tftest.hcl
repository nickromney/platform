# Some components are installed because another toggle needs them. Every place
# that tells a script what is installed must say so too: sync-gitea.sh and
# sync-gitea-policies.sh prune what these outputs call off. In the fast tier
# because a wrong value here removes a running component on the next sync.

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
