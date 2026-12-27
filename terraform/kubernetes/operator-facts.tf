locals {
  operator_facts = {
    schema_version                  = "0.2"
    target                          = local.runtime_artifact_scope
    cni_provider                    = var.cni_provider
    enable_cilium                   = local.enable_cilium_effective
    provision_kind_cluster          = var.provision_kind_cluster
    enable_cilium_wireguard         = var.enable_cilium_wireguard
    enable_hubble                   = var.enable_hubble
    enable_argocd                   = var.enable_argocd
    enable_gitea                    = var.enable_gitea
    enable_policies                 = var.enable_policies
    enable_cilium_policies          = var.enable_cilium_policies
    enable_app_of_apps              = var.enable_app_of_apps
    enable_cilium_policy_audit_mode = var.enable_cilium_policy_audit_mode
    enable_victoria_logs            = var.enable_victoria_logs
    enable_headlamp                 = var.enable_headlamp
    enable_gateway_tls              = var.enable_gateway_tls
    # Components another toggle can bring in are published as installed, not as
    # asked for: the health checks expect what this file says is on.
    enable_cert_manager             = local.enable_cert_manager_effective
    enable_sso                      = var.enable_sso
    sso_provider                    = var.sso_provider
    enable_prometheus               = var.enable_prometheus
    enable_metrics_server           = var.enable_metrics_server
    enable_external_secrets         = var.enable_external_secrets
    enable_progressive_delivery     = var.enable_progressive_delivery
    enable_grafana                  = var.enable_grafana
    enable_alertmanager             = var.enable_alertmanager
    enable_otel_gateway             = local.enable_otel_gateway_effective
    enable_observability_agent      = var.enable_observability_agent
    enable_image_signing            = var.enable_image_signing
    enable_actions_runner           = var.enable_actions_runner
    enable_apim_simulator           = local.enable_apim_simulator_effective
    enable_subnetcalc_apim_gateway  = var.enable_subnetcalc_apim_gateway
    enable_agentgateway_ai_gateway  = var.enable_agentgateway_ai_gateway
    enable_app_repo_subnetcalc      = var.enable_app_repo_subnetcalc
    enable_app_repo_sentiment       = var.enable_app_repo_sentiment
    enable_uat_apps                 = var.enable_uat_apps
    prefer_external_workload_images = var.prefer_external_workload_images
    prefer_external_platform_images = var.prefer_external_platform_images
    enable_gitops_repo              = local.enable_gitops_repo
    cluster_name                    = var.cluster_name
    argocd_namespace                = var.argocd_namespace
    gateway_https_host_port         = var.gateway_https_host_port
    platform_base_domain            = var.platform_base_domain
    platform_admin_base_domain      = var.platform_admin_base_domain
    keycloak_realm                  = var.keycloak_realm

    headlamp_oidc_skip_tls_verify        = var.headlamp_oidc_skip_tls_verify
    headlamp_cluster_role_binding_create = var.headlamp_cluster_role_binding_create

    # Read by check-cluster-health.sh. A key missing here does not fail: the
    # reader falls back to the variables.tf default, so a stage that overrides
    # it (gitea_repo_owner = "platform") is checked against the wrong value.
    # tests/operator-facts.bats holds this list to what the checkers read.
    expose_admin_nodeports      = var.expose_admin_nodeports
    admin_route_allowlist_cidrs = local.admin_route_allowlist_cidrs_effective
    argocd_server_node_port     = var.argocd_server_node_port
    hubble_ui_node_port         = var.hubble_ui_node_port
    gitea_http_node_port        = var.gitea_http_node_port
    gitea_ssh_node_port         = var.gitea_ssh_node_port
    grafana_ui_host_port        = var.grafana_ui_host_port
    gitea_ssh_username          = var.gitea_ssh_username
    gitea_admin_username        = var.gitea_admin_username
    gitea_repo_owner            = var.gitea_repo_owner
  }
}

resource "local_file" "operator_facts" {
  filename             = "${local.run_dir}/operator-facts.json"
  content              = jsonencode(local.operator_facts)
  file_permission      = "0644"
  directory_permission = "0700"
}
