const meta = {
  index: {
    type: 'page',
    title: 'Start'
  },
  tutorials: {
    type: 'page',
    title: 'Tutorials',
    items: {
      'first-minimal-cluster': 'Run the minimal cluster',
      'first-kind-stack': 'Run the Kind stack',
      'kind-walkthrough': 'Kind full walkthrough',
      'lima-walkthrough': 'Lima full walkthrough',
      'container-workflow': 'Build and use containers',
      'first-app-loop': 'Run an app locally'
    }
  },
  journeys: {
    type: 'page',
    title: 'Journeys',
    items: {
      index: 'All journeys',
      kubernetes: 'Learn Kubernetes',
      'terraform-terragrunt': 'Learn Terraform and Terragrunt',
      'cilium-hubble': 'Learn Cilium and Hubble',
      kyverno: 'Learn Kyverno',
      'argocd-gitops': 'Learn GitOps with Argo CD',
      'gitea-version-control': 'Learn Gitea',
      'sso-dex-keycloak': 'Learn SSO with Dex and Keycloak',
      'apis-apim-simulator': 'Learn APIs with APIM simulator',
      gaps: 'Closure index'
    }
  },
  concepts: {
    type: 'page',
    title: 'Concepts',
    items: {
      'mental-model': 'Mental model',
      minimal: 'Minimal and full',
      'stage-ladder': 'Stage ladder',
      'reader-paths': 'Reader paths',
      'iac-boundaries': 'IaC boundaries',
      'terraform-opentofu-terragrunt': 'Terraform, OpenTofu, and Terragrunt',
      'manifest-assembly': 'Manifest assembly',
      'platform-pathways': 'Platform pathways',
      'version-management': 'Version management',
      'identity-and-access': 'Identity and access',
      'local-runtimes': 'Local runtimes',
      visuals: 'Visual explanations'
    }
  },
  operations: {
    type: 'page',
    title: 'Operations',
    items: {
      prerequisites: 'Prerequisites',
      'tooling-requirements': 'Tooling requirements',
      minimal: 'Run and maintain minimal',
      'daily-loop': 'Daily loop',
      'guided-workflows': 'Guided workflows',
      'health-and-urls': 'Health and URLs',
      'review-environments': 'Review environments',
      footguns: 'Footguns',
      'reset-and-cleanup': 'Reset and cleanup',
      troubleshooting: 'Troubleshooting'
    }
  },
  apps: {
    type: 'page',
    title: 'Sample Apps',
    items: {
      'patterns': 'Application patterns',
      'apim-simulator': 'APIM simulator',
      'platform-mcp': 'Platform MCP',
      idp: 'IDP API, SDK, and MCP',
      subnetcalc: 'Subnetcalc',
      sentiment: 'Sentiment'
    }
  },
  security: {
    type: 'page',
    title: 'Security',
    items: {
      'hardening-choices': 'Hardening choices',
      cilium: 'Cilium policy',
      hubble: 'Hubble flow evidence',
      kyverno: 'Kyverno admission',
      'public-demo-boundary': 'Public demo boundary'
    }
  },
  reference: {
    type: 'page',
    title: 'Reference',
    items: {
      commands: 'Commands',
      minimal: 'Minimal reference',
      contracts: 'Contracts',
      'shell-scripts': 'Shell scripts',
      makefiles: 'Makefiles',
      'repository-map': 'Repository map',
      glossary: 'Glossary'
    }
  }
} as const

export default meta
