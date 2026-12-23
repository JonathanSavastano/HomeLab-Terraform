terraform {
  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.6.0"
    }
  }
}

provider "kubernetes" {
  config_path    = "~/.kube/config"
  config_context = "k3d-HomeLabCluster"
}

# --------------- RESOURCES --------------------
resource "kubernetes_deployment_v1" "web-dep" {
  metadata {
    labels = {
      app = "web-dep"
    }
    name = "web-dep"
  }

  spec {
    replicas = 2
    selector {
      match_labels = {
        app = "web-dep"
      }
    }
    template {
      metadata {
        labels = {
          app = "web-dep"
        }
      }
      spec {
        container {
          image = "nginx:1.21.6"
          name  = "nginx"
          port {
            container_port = 80
          }
          volume_mount {
            name       = "site"
            mount_path = "/usr/share/nginx/html"
            read_only  = true
          }
        }
        volume {
          name = "site"
          config_map {
            name = kubernetes_config_map_v1.site.metadata[0].name
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "web-dep" {
  metadata {
    name = "web-dep"
    labels = {
      app = "web-dep"
    }
  }
  spec {
    selector = {
      app = kubernetes_deployment_v1.web-dep.spec[0].template[0].metadata[0].labels.app
    }
    port {
      port        = 80
      target_port = 80
    }
  }
}

resource "kubernetes_ingress_v1" "web-ingress" {
  metadata {
    name = "web-ingress"
  }
  spec {
    tls {
      hosts       = ["web-dep.192.168.0.12.nip.io"]
      secret_name = "wildcard-lab-tls"
    }
    rule {
      host = "web-dep.192.168.0.12.nip.io"
      http {
        path {
          backend {
            service {
              name = kubernetes_service_v1.web-dep.metadata[0].name
              port {
                number = kubernetes_service_v1.web-dep.spec[0].port[0].port
              }
            }
          }
          path      = "/"
          path_type = "Prefix"
        }
      }
    }
  }
}

resource "kubernetes_config_map_v1" "site" {
  metadata {
    name = "site-html"
  }
  data = {
    "index.html" = file("${path.module}/site/index.html")
  }
}