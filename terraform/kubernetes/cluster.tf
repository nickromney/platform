resource "local_file" "containerd_hosts_dockerio" {
  count = var.provision_kind_cluster ? 1 : 0

  filename             = "${local.containerd_certs_dir}/docker.io/hosts.toml"
  directory_permission = "0755"
  file_permission      = "0644"

  # Prefer the host-local registry cache when enabled, then fall back to
  # Google's Docker Hub mirror and finally Docker Hub itself.
  content = trimspace(join("\n", [
    "server = \"https://registry-1.docker.io\"",
    "",
    local.host_local_registry_enabled ? "[host.\"${local.host_local_registry_scheme_effective}://${local.host_local_registry_host_effective}\"]" : "",
    local.host_local_registry_enabled ? "  capabilities = [\"pull\", \"resolve\"]" : "",
    local.host_local_registry_enabled && local.host_local_registry_scheme_effective == "http" ? "  skip_verify = true" : "",
    local.host_local_registry_enabled ? "" : "",
    "# Google's Docker Hub mirror - no rate limits for public images",
    "[host.\"https://mirror.gcr.io\"]",
    "  capabilities = [\"pull\", \"resolve\"]",
    "",
    "# Fallback to Docker Hub directly",
    "[host.\"https://registry-1.docker.io\"]",
    "  capabilities = [\"pull\", \"resolve\"]",
  ]))
}

resource "local_file" "containerd_hosts_upstream_registry_mirrors" {
  for_each = var.provision_kind_cluster && local.host_local_registry_enabled ? local.host_local_registry_mirror_registries : toset([])

  filename             = "${local.containerd_certs_dir}/${each.value}/hosts.toml"
  directory_permission = "0755"
  file_permission      = "0644"

  content = trimspace(join("\n", compact([
    "server = \"https://${each.value}\"",
    "",
    "[host.\"${local.host_local_registry_scheme_effective}://${local.host_local_registry_host_effective}\"]",
    "  capabilities = [\"pull\", \"resolve\"]",
    local.host_local_registry_scheme_effective == "http" ? "  skip_verify = true" : "",
    "",
    "[host.\"https://${each.value}\"]",
    "  capabilities = [\"pull\", \"resolve\"]",
  ])))
}

resource "local_file" "containerd_hosts_gitea" {
  count = var.provision_kind_cluster ? 1 : 0

  filename             = "${local.containerd_certs_dir}/${var.gitea_registry_host}/hosts.toml"
  directory_permission = "0755"
  file_permission      = "0644"

  content = trimspace(join("\n", compact([
    "server = \"${var.gitea_registry_scheme}://${var.gitea_registry_host}\"",
    "",
    "[host.\"${var.gitea_registry_scheme}://${local.gitea_registry_node_host_effective}\"]",
    "  capabilities = [\"pull\", \"resolve\"]",
    var.gitea_registry_scheme == "http" ? "  skip_verify = true" : "",
  ])))
}

resource "local_file" "containerd_hosts_host_local_registry" {
  count = var.provision_kind_cluster && local.host_local_registry_enabled ? 1 : 0

  filename             = "${local.containerd_certs_dir}/${local.host_local_registry_host_effective}/hosts.toml"
  directory_permission = "0755"
  file_permission      = "0644"

  content = trimspace(join("\n", compact([
    "server = \"${local.host_local_registry_scheme_effective}://${local.host_local_registry_host_effective}\"",
    "",
    "[host.\"${local.host_local_registry_scheme_effective}://${local.host_local_registry_host_effective}\"]",
    "  capabilities = [\"pull\", \"resolve\"]",
    local.host_local_registry_scheme_effective == "http" ? "  skip_verify = true" : "",
  ])))
}

resource "local_file" "kind_config" {
  count = var.provision_kind_cluster ? 1 : 0

  filename = local.kind_config_path_expanded

  content = templatefile("${local.stack_dir}/templates/kind-config.yaml.tpl", {
    workers                              = local.kind_workers
    ports                                = local.extra_port_mappings
    extra_mounts                         = local.kind_extra_mounts
    api_server_port                      = var.kind_api_server_port
    control_plane_kubeadm_config_patches = local.kind_control_plane_kubeadm_config_patches
    kube_proxy_mode                      = var.cilium_kube_proxy_replacement ? "none" : "iptables"
    disable_default_cni                  = local.kind_disable_default_cni
  })
}

# The cluster is created by the pinned kind CLI (.devcontainer/toolchain-versions.sh)
# from the rendered local_file.kind_config, not by the tehcyx/kind provider.
# The provider embeds its own copy of kind, and its latest release (v0.11.0)
# embeds kind v0.31.0, which renders kubeadm v1beta3 config that Kubernetes
# 1.37's kubeadm rejects. Driving the CLI keeps node images and the kind that
# understands them on one pin.
resource "terraform_data" "kind_cluster" {
  count = var.provision_kind_cluster ? 1 : 0

  # Everything kind reads at create time. A change to any of it needs a new
  # cluster, which is what the provider's ForceNew attributes used to do.
  triggers_replace = {
    name            = var.cluster_name
    node_image      = var.node_image
    kind_config_sha = sha256(local_file.kind_config[0].content)
    kubeconfig_path = local.kubeconfig_path_expanded
  }

  # Destroy-time provisioners can only read self, so carry what delete needs.
  input = {
    name            = var.cluster_name
    kubeconfig_path = local.kubeconfig_path_expanded
  }

  provisioner "local-exec" {
    command     = "kind create cluster --name \"$KIND_CLUSTER_NAME\" --image \"$KIND_NODE_IMAGE\" --config \"$KIND_CONFIG_PATH\" --kubeconfig \"$KIND_KUBECONFIG_PATH\""
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KIND_CLUSTER_NAME    = var.cluster_name
      KIND_NODE_IMAGE      = var.node_image
      KIND_CONFIG_PATH     = local_file.kind_config[0].filename
      KIND_KUBECONFIG_PATH = local.kubeconfig_path_expanded
    }
  }

  provisioner "local-exec" {
    when        = destroy
    command     = "kind delete cluster --name \"$KIND_CLUSTER_NAME\" --kubeconfig \"$KIND_KUBECONFIG_PATH\""
    interpreter = ["/bin/bash", "-c"]
    environment = {
      KIND_CLUSTER_NAME    = self.input.name
      KIND_KUBECONFIG_PATH = self.input.kubeconfig_path
    }
  }

  depends_on = [
    local_file.containerd_hosts_dockerio,
    local_file.containerd_hosts_gitea,
    local_file.containerd_hosts_host_local_registry,
    local_file.containerd_hosts_upstream_registry_mirrors,
    local_file.kind_config,
  ]
}

resource "null_resource" "ensure_kind_kubeconfig" {
  triggers = {
    cluster_id         = var.provision_kind_cluster ? terraform_data.kind_cluster[0].id : "external:${local.kubeconfig_path_expanded}:${length(trimspace(var.kubeconfig_context)) > 0 ? trimspace(var.kubeconfig_context) : "default"}"
    kubeconfig_path    = local.kubeconfig_path_expanded
    ensure_script_sha  = filesha256("${local.repo_root}/kubernetes/kind/scripts/ensure-kind-kubeconfig.sh")
    rewrite_script_sha = filesha256("${local.repo_root}/kubernetes/kind/scripts/rewrite-devcontainer-kubeconfig.sh")
  }

  provisioner "local-exec" {
    command     = "bash \"${local.repo_root}/kubernetes/kind/scripts/ensure-kind-kubeconfig.sh\" --execute"
    interpreter = ["/bin/bash", "-c"]
    environment = {
      CLUSTER_NAME                = var.cluster_name
      KUBECONFIG_PATH             = local.kubeconfig_path_expanded
      GLOBAL_KUBECONFIG_PATH      = abspath(pathexpand("~/.kube/config"))
      MERGE_KUBECONFIG_TO_DEFAULT = "0"
    }
  }
}

# The variables preload-image-rules.json asks about, so that the script leaves
# out the images this configuration does not use.
locals {
  preload_settings = merge(
    { for name, on in local.component_toggles : name => tostring(on) },
    {
      cni_provider                     = local.cni_provider_effective
      enable_alertmanager              = tostring(var.enable_alertmanager)
      enable_argocd                    = tostring(var.enable_argocd)
      prefer_hardened_component_images = tostring(var.prefer_hardened_component_images)
    },
  )
}

resource "null_resource" "preload_images" {
  count = var.enable_image_preload && var.provision_kind_cluster ? 1 : 0

  triggers = merge(local.preload_settings, {
    cluster_id          = terraform_data.kind_cluster[0].id
    preload_script      = filesha256("${local.stack_dir}/scripts/preload-images.sh")
    preload_image_set   = filesha256(local.preload_image_list_path_effective)
    preload_library     = filesha256("${local.stack_dir}/scripts/locked-images.sh")
    preload_rules       = filesha256("${local.stack_dir}/preload-image-rules.json")
    preload_image_list  = local.preload_image_list_path_effective
    preload_parallelism = tostring(var.image_preload_parallelism)
  })

  provisioner "local-exec" {
    command = "${local.stack_dir}/scripts/preload-images.sh --execute --cluster ${var.cluster_name} --parallelism ${var.image_preload_parallelism} --image-list \"$PRELOAD_IMAGE_LIST\""
    environment = merge(
      { for name, value in local.preload_settings : "PRELOAD_${upper(name)}" => value },
      { PRELOAD_IMAGE_LIST = local.preload_image_list_path_effective },
    )
  }

  depends_on = [
    terraform_data.kind_cluster,
    null_resource.ensure_kind_kubeconfig,
    null_resource.kind_restart_containerd_on_registry_config_change,
  ]
}

resource "null_resource" "kind_restart_containerd_on_registry_config_change" {
  count = var.provision_kind_cluster ? 1 : 0

  triggers = {
    cluster_id                 = terraform_data.kind_cluster[0].id
    dockerio_hosts_toml_sha    = sha256(local_file.containerd_hosts_dockerio[0].content)
    gitea_registry_host        = var.gitea_registry_host
    gitea_registry_node_host   = local.gitea_registry_node_host_effective
    gitea_hosts_toml_sha       = sha256(local_file.containerd_hosts_gitea[0].content)
    host_local_registry_host   = local.host_local_registry_host_effective
    host_local_registry_scheme = local.host_local_registry_scheme_effective
    host_local_registry_sha    = local.host_local_registry_enabled ? sha256(local_file.containerd_hosts_host_local_registry[0].content) : ""
    upstream_registry_mirrors_sha = sha256(jsonencode({
      for registry, file in local_file.containerd_hosts_upstream_registry_mirrors :
      registry => file.content
    }))
    script_sha = filesha256("${local.stack_dir}/scripts/restart-kind-containerd.sh")
  }

  provisioner "local-exec" {
    command = "bash \"${local.stack_dir}/scripts/restart-kind-containerd.sh\" --execute"
    environment = {
      CLUSTER_NAME               = var.cluster_name
      EXPECTED_KIND_NODE_COUNT   = tostring(var.worker_count + 1)
      KIND_DISABLE_DEFAULT_CNI   = tostring(local.kind_disable_default_cni)
      KUBECONFIG                 = local.kubeconfig_path_expanded
      NODE_READY_WRAP_SECONDS    = tostring(local.platform_wait_seconds.node_ready_wrap)
      NODE_READY_TIMEOUT_SECONDS = tostring(local.platform_wait_seconds.node_ready)
    }
  }

  depends_on = [
    terraform_data.kind_cluster,
    null_resource.ensure_kind_kubeconfig,
    local_file.containerd_hosts_dockerio,
    local_file.containerd_hosts_gitea,
    local_file.containerd_hosts_host_local_registry,
    local_file.containerd_hosts_upstream_registry_mirrors,
  ]
}
