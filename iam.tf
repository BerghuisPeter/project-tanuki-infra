# Service account for Cloud Run services to assume at runtime
resource "google_service_account" "cloudrun_runtime" {
  account_id   = "tanuki-cloudrun-runtime"
  display_name = "Tanuki Cloud Run Runtime"
}

# Roles for the Runtime Service Account (now also used by CI/CD)
# 1. Standard Cloud Run runtime roles
resource "google_project_iam_member" "runtime_logging" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.cloudrun_runtime.email}"
}

resource "google_project_iam_member" "runtime_monitoring" {
  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.cloudrun_runtime.email}"
}

resource "google_project_iam_member" "runtime_secret_accessor" {
  project = var.project_id
  role    = "roles/secretmanager.secretAccessor"
  member  = "serviceAccount:${google_service_account.cloudrun_runtime.email}"
}

# 2. CI/CD roles (to build/push images and trigger revisions)
resource "google_project_iam_member" "runtime_gar_writer" {
  project = var.project_id
  role    = "roles/artifactregistry.writer"
  member  = "serviceAccount:${google_service_account.cloudrun_runtime.email}"
}

resource "google_project_iam_member" "runtime_run_developer" {
  project = var.project_id
  role    = "roles/run.developer"
  member  = "serviceAccount:${google_service_account.cloudrun_runtime.email}"
}

# 3. Allow it to use itself when creating revisions
resource "google_service_account_iam_member" "runtime_act_as_self" {
  service_account_id = google_service_account.cloudrun_runtime.name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.cloudrun_runtime.email}"
}

# Dedicated identity for the enrichment worker. goshuin-service only accepts
# internal calls whose OIDC token is issued for this service account's email.
# The worker fetches that token from the metadata server, so no token-creator
# role or run.invoker binding is needed.
resource "google_service_account" "enrichment_worker" {
  account_id   = "enrichment-worker"
  display_name = "Tanuki Enrichment Worker"
}

# The runtime SA is what CI/CD deploys with (it holds roles/run.developer), so it
# must be allowed to act as the worker SA when creating revisions. Granted on the
# worker SA only, not project-wide.
resource "google_service_account_iam_member" "runtime_act_as_enrichment_worker" {
  service_account_id = google_service_account.enrichment_worker.name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.cloudrun_runtime.email}"
}

locals {
  enrichment_worker_roles = [
    "roles/logging.logWriter",
    "roles/monitoring.metricWriter",
    "roles/secretmanager.secretAccessor", # google_maps_api_key, gemini_api_key
  ]
}

resource "google_project_iam_member" "enrichment_worker_roles" {
  for_each = toset(local.enrichment_worker_roles)
  project  = var.project_id
  role     = each.value
  member   = "serviceAccount:${google_service_account.enrichment_worker.email}"
}

# The Terraform Management Service Account is usually created once manually
# to 'bootstrap' the project, but we can also define it here to manage its 
# permissions and ensure it exists.

resource "google_service_account" "terraform_mgmt" {
  account_id   = "terraform-mgmt"
  display_name = "Terraform Management"
}

# Roles for the Terraform Management Service Account to manage the project
# Note: You need to apply these once with a user account that has 'Project Owner' 
# or 'IAM Security Admin' permissions.

locals {
  terraform_mgmt_roles = [
    "roles/run.admin",
    "roles/artifactregistry.admin",
    "roles/iam.serviceAccountUser",
    "roles/iam.securityAdmin",
    "roles/storage.admin",
    "roles/secretmanager.admin",
    "roles/dns.admin",
    "roles/pubsub.admin"
  ]
}

resource "google_project_iam_member" "terraform_mgmt_roles" {
  for_each = toset(local.terraform_mgmt_roles)
  project  = var.project_id
  role     = each.value
  member   = "serviceAccount:${google_service_account.terraform_mgmt.email}"
}

resource "google_project_iam_member" "backend_signer" {
  project = var.project_id
  role    = "roles/iam.serviceAccountTokenCreator"
  member  = "serviceAccount:${google_service_account.cloudrun_runtime.email}"
}