# Service account for Cloud Run services to assume at runtime
resource "google_service_account" "cloudrun_runtime" {
  account_id   = "tanuki-cloudrun-runtime"
  display_name = "Tanuki Cloud Run Runtime"
}

# Roles for the Runtime Service Account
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

# 2. LEGACY CI/CD roles. App-repo pipelines still deploy as this SA, which means every
# service running as it can also push images and deploy revisions. Superseded by
# google_service_account.deployer below.
# TODO: once the app repos deploy as tanuki-deployer, delete runtime_gar_writer,
# runtime_run_developer, runtime_act_as_self and runtime_act_as_enrichment_worker.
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
  ]
}

resource "google_project_iam_member" "enrichment_worker_roles" {
  for_each = toset(local.enrichment_worker_roles)
  project  = var.project_id
  role     = each.value
  member   = "serviceAccount:${google_service_account.enrichment_worker.email}"
}

# Secret access is granted per secret, not project-wide, so the worker can read
# only the secrets it is wired to in main.tf (local.enrichment_worker_secret_env)
# and not db_password, jwt_secret, etc.
resource "google_secret_manager_secret_iam_member" "enrichment_worker_secrets" {
  for_each  = toset([for s in local.enrichment_worker_secret_env : s.secret])
  project   = var.project_id
  secret_id = each.value
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.enrichment_worker.email}"
}

# Dedicated identity for app-repo CI/CD: push images and deploy revisions, nothing else.
# It holds no runtime permissions (secrets, bucket, token signing), so a leaked pipeline
# credential cannot read data, and a compromised service cannot deploy.
resource "google_service_account" "deployer" {
  account_id   = "tanuki-deployer"
  display_name = "Tanuki CI/CD Deployer"
}

locals {
  deployer_roles = [
    "roles/run.developer",
    "roles/artifactregistry.writer",
  ]

  # Service accounts the deployer may attach to the revisions it creates.
  deployer_act_as = {
    runtime           = google_service_account.cloudrun_runtime.name
    enrichment_worker = google_service_account.enrichment_worker.name
  }
}

resource "google_project_iam_member" "deployer_roles" {
  for_each = toset(local.deployer_roles)
  project  = var.project_id
  role     = each.value
  member   = "serviceAccount:${google_service_account.deployer.email}"
}

resource "google_service_account_iam_member" "deployer_act_as" {
  for_each           = local.deployer_act_as
  service_account_id = each.value
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.deployer.email}"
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

# Lets the runtime SA sign blobs as itself (signed URL uploads to the assets bucket).
# Granted on the SA itself, NOT project-wide: a project-level TokenCreator would let
# any compromised service mint tokens for every SA in the project, including terraform-mgmt.
resource "google_service_account_iam_member" "runtime_sign_as_self" {
  service_account_id = google_service_account.cloudrun_runtime.name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = "serviceAccount:${google_service_account.cloudrun_runtime.email}"
}