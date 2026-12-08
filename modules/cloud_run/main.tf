variable "service_name" {
  type = string
}

variable "region" {
  type = string
}

variable "image" {
  type = string
}

variable "env_vars" {
  type = list(object({
    name  = string
    value = string
  }))
  default = []
}

variable "secret_env_vars" {
  type = list(object({
    name    = string
    secret  = string
    version = string
  }))
  default = []
}

variable "service_account" {
  description = "The service account to run the Cloud Run service as"
  type        = string
  default     = null
}

variable "domain_name" {
  description = "The domain name to map to this service (optional)"
  type        = string
  default     = null
}

variable "container_command" {
  description = "The command to run in the container"
  type        = list(string)
  default     = null
}

variable "container_args" {
  description = "The arguments to pass to the container command"
  type        = list(string)
  default     = null
}

variable "allow_unauthenticated" {
  description = "Grant roles/run.invoker to allUsers. Set to false for services that must only be called by specific identities (e.g. Pub/Sub push, internal workers)."
  type        = bool
  default     = true
}

resource "google_cloud_run_v2_service" "default" {
  name     = var.service_name
  location = var.region
  ingress  = "INGRESS_TRAFFIC_ALL"

  template {
    service_account = var.service_account
    containers {
      image   = var.image
      command = var.container_command
      args    = var.container_args

      dynamic "env" {
        for_each = var.env_vars
        content {
          name  = env.value.name
          value = env.value.value
        }
      }

      dynamic "env" {
        for_each = var.secret_env_vars
        content {
          name = env.value.name
          value_source {
            secret_key_ref {
              secret  = env.value.secret
              version = env.value.version
            }
          }
        }
      }
    }
  }
  # noinspection HCLUnknownDeclaration
  lifecycle {
    ignore_changes = [
      client,
      client_version,
      template[0].labels,
      template[0].containers[0].image,
    ]
  }
}

# Allow public access to the service
resource "google_cloud_run_v2_service_iam_member" "public_access" {
  count    = var.allow_unauthenticated ? 1 : 0
  name     = google_cloud_run_v2_service.default.name
  location = google_cloud_run_v2_service.default.location
  role     = "roles/run.invoker"
  member   = "allUsers"
}

# Adding `count` changes the address; without this the existing binding would be
# destroyed and recreated, briefly un-publishing every service.
moved {
  from = google_cloud_run_v2_service_iam_member.public_access
  to   = google_cloud_run_v2_service_iam_member.public_access[0]
}

# Domain mapping (optional)
resource "google_cloud_run_domain_mapping" "default" {
  count    = var.domain_name != null ? 1 : 0
  location = var.region
  name     = var.domain_name

  metadata {
    namespace = google_cloud_run_v2_service.default.project
  }

  spec {
    route_name = google_cloud_run_v2_service.default.name
  }
}

output "service_url" {
  value = google_cloud_run_v2_service.default.uri
}

output "service_name" {
  value = google_cloud_run_v2_service.default.name
}

output "location" {
  value = google_cloud_run_v2_service.default.location
}

output "project" {
  value = google_cloud_run_v2_service.default.project
}

output "domain_mapping_status" {
  value = length(google_cloud_run_domain_mapping.default) > 0 ? google_cloud_run_domain_mapping.default[0].status : null
}
