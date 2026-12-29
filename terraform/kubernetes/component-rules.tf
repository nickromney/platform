# Which components and Argo CD apps the toggles call for.
#
# The rules are data, in component-rules.json, because shell scripts need the
# same answers: scripts/operator-facts.sh reads the same file. This file reads
# nothing but that data, the toggles and local.repo_root, so tests/component-rules.bats can lift
# it out whole and evaluate it for every combination of toggles.
locals {
  component_rules = jsondecode(file("${local.repo_root}/terraform/kubernetes/component-rules.json"))

  component_toggles = {
    enable_actions_runner          = var.enable_actions_runner
    enable_agentgateway_ai_gateway = var.enable_agentgateway_ai_gateway
    enable_apim_simulator          = var.enable_apim_simulator
    enable_app_of_apps             = var.enable_app_of_apps
    enable_app_repo_sentiment      = var.enable_app_repo_sentiment
    enable_app_repo_subnetcalc     = var.enable_app_repo_subnetcalc
    enable_cert_manager            = var.enable_cert_manager
    enable_cilium_policies         = var.enable_cilium_policies
    enable_external_secrets        = var.enable_external_secrets
    enable_gateway_tls             = var.enable_gateway_tls
    enable_gitea                   = var.enable_gitea
    enable_grafana                 = var.enable_grafana
    enable_headlamp                = var.enable_headlamp
    enable_hubble                  = var.enable_hubble
    enable_metrics_server          = var.enable_metrics_server
    enable_observability_agent     = var.enable_observability_agent
    enable_otel_gateway            = var.enable_otel_gateway
    enable_policies                = var.enable_policies
    enable_progressive_delivery    = var.enable_progressive_delivery
    enable_prometheus              = var.enable_prometheus
    enable_sso                     = var.enable_sso
    enable_subnetcalc_apim_gateway = var.enable_subnetcalc_apim_gateway
    enable_uat_apps                = var.enable_uat_apps
    enable_victoria_logs           = var.enable_victoria_logs
  }

  component_needed = {
    for name, rule in local.component_rules.components : name => anytrue([
      for alternative in rule.any_of : alltrue([for toggle in alternative : local.component_toggles[toggle]])
    ])
  }

  enable_cert_manager_effective   = local.component_needed["cert_manager"]
  enable_otel_gateway_effective   = local.component_needed["otel_gateway"]
  enable_observability_effective  = local.component_needed["observability"]
  enable_apim_simulator_effective = local.component_needed["apim_simulator"]
  enable_mcp_effective            = local.component_needed["mcp"]

  argocd_app_inputs = merge(local.component_toggles, local.component_needed)
  argocd_apps_needed = [
    for app in local.component_rules.argocd_apps : app if anytrue([
      for alternative in app.any_of : alltrue([for name in alternative : local.argocd_app_inputs[name]])
    ])
  ]
  argocd_app_names_needed = [for app in local.argocd_apps_needed : app.name]
}
