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
# runtime_run_developer, runtime_act_as_self, runtime_act_as_enrichment_worker and
# runtime_act_as_service_runtime.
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

# Dedicated runtime identities for auth-service and goshuin-service. They used to share
# tanuki-cloudrun-runtime, which made them indistinguishable to profile-service: it
# allowlists callers of /internal/** by the email in their OIDC identity token.
# Minting that token needs no IAM (the service asks the metadata server for a token for
# its own account), so nothing below is for token minting. Everything below only carries
# over what each service already had through the shared account, scoped to that service:
#   - both:    log/metric writing and the secrets from local.common_secret_env, per secret
#   - goshuin: assets bucket access, Pub/Sub publishing and signing V4 URLs as itself
# profile-service, socket, tiles, the frontend and the migration job stay on the shared account.
resource "google_service_account" "auth_service" {
  account_id   = "tanuki-auth-runtime"
  display_name = "Tanuki Auth Service Runtime"
}

resource "google_service_account" "goshuin_service" {
  account_id   = "tanuki-goshuin-runtime"
  display_name = "Tanuki Goshuin Service Runtime"
}

locals {
  service_runtime_accounts = {
    auth_service    = google_service_account.auth_service
    goshuin_service = google_service_account.goshuin_service
  }

  service_runtime_roles = [
    "roles/logging.logWriter",
    "roles/monitoring.metricWriter",
  ]

  service_runtime_secrets = distinct([for s in local.common_secret_env : s.secret])

  service_runtime_role_bindings = {
    for pair in setproduct(keys(local.service_runtime_accounts), local.service_runtime_roles) :
    "${pair[0]}/${pair[1]}" => { account = pair[0], role = pair[1] }
  }

  service_runtime_secret_bindings = {
    for pair in setproduct(keys(local.service_runtime_accounts), local.service_runtime_secrets) :
    "${pair[0]}/${pair[1]}" => { account = pair[0], secret = pair[1] }
  }
}

resource "google_project_iam_member" "service_runtime_roles" {
  for_each = local.service_runtime_role_bindings
  project  = var.project_id
  role     = each.value.role
  member   = "serviceAccount:${local.service_runtime_accounts[each.value.account].email}"
}

# Per secret, never project-wide. Revision creation validates access to every secret the
# revision references, so the services depend on these bindings in main.tf.
resource "google_secret_manager_secret_iam_member" "service_runtime_secrets" {
  for_each  = local.service_runtime_secret_bindings
  project   = var.project_id
  secret_id = each.value.secret
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${local.service_runtime_accounts[each.value.account].email}"
}

# goshuin-service signs V4 upload URLs with its own credentials (no key JSON is configured),
# which goes through IAM signBlob. Same grant the shared account has, on goshuin's own account only.
resource "google_service_account_iam_member" "goshuin_sign_as_self" {
  service_account_id = google_service_account.goshuin_service.name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = "serviceAccount:${google_service_account.goshuin_service.email}"
}

# CI/CD deploys revisions of these services, so the deploying identities must be allowed to
# act as the services' new accounts (same reason as runtime_act_as_enrichment_worker).
# Without this the next image deploy of auth-service or goshuin-service fails with
# "iam.serviceaccounts.actAs denied". The deployer side lives in local.deployer_act_as below.
# TODO: delete together with runtime_act_as_enrichment_worker once CI deploys as tanuki-deployer.
resource "google_service_account_iam_member" "runtime_act_as_service_runtime" {
  for_each           = local.service_runtime_accounts
  service_account_id = each.value.name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.cloudrun_runtime.email}"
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
    auth_service      = google_service_account.auth_service.name
    goshuin_service   = google_service_account.goshuin_service.name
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