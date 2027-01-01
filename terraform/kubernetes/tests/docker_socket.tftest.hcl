# Only the in-cluster Actions runner needs the host's Docker socket.

variables {
  cni_provider  = "none"
  enable_hubble = false
  enable_argocd = false
  enable_gitea  = false
}

run "docker_socket_is_not_mounted_by_default" {
  command = plan

  assert {
    condition     = !strcontains(local_file.kind_config[0].content, "docker.sock")
    error_message = "Expected kind nodes not to get the host's Docker socket unless asked"
  }
}

run "docker_socket_is_mounted_when_asked" {
  command = plan

  variables {
    enable_docker_socket_mount = true
  }

  assert {
    condition     = strcontains(local_file.kind_config[0].content, "docker.sock")
    error_message = "Expected enable_docker_socket_mount=true to mount the Docker socket"
  }
}
