data "google_project" "current" {
  project_id = var.project_id
}

# Common environment variables
locals {
  # Dynamically construct the CORS allowed origins
  # We include the custom frontend domains if provided, AND the GRC generated URL.
  # We also include any additional origins from var.app_cors_allowed_origins.
  all_cors_origins = split(";", var.app_cors_allowed_origins)

  # Join the origins with a semicolon (;) as requested
  dynamic_cors_list = join(";", distinct(local.all_cors_origins))

  # Domain Logic
  base_domain = "project-tanuki.net"
  # dev: dev.auth.project-tanuki.net
  # prod: auth.project-tanuki.net
  service_domain_suffix = var.environment == "dev" ? "dev." : ""

  front_domain   = "${local.service_domain_suffix}${local.base_domain}"
  auth_domain    = "${local.service_domain_suffix}auth.${local.base_domain}"
  profile_domain = "${local.service_domain_suffix}profile.${local.base_domain}"
  socket_domain  = "${local.service_domain_suffix}socket.${local.base_domain}"
  goshuin_domain = "${local.service_domain_suffix}goshuin.${local.base_domain}"
  tiles_domain   = "${local.service_domain_suffix}tiles.${local.base_domain}"

  # Internal service-to-service auth (enrichment worker -> goshuin-service).
  # This single value is both the worker's request URL / OIDC token audience
  # (GOSHUIN_SERVICE_URL) and goshuin-service's INTERNAL_AUTH_AUDIENCE. They must
  # match character for character, so it is defined exactly once and has no trailing slash.
  # We use the deterministic run.app URL rather than module.goshuin_service.service_url:
  # the latter would make goshuin-service's env depend on its own uri (dependency cycle).
  goshuin_service_name    = "tanuki-back-goshuin-service"
  goshuin_internal_url    = "https://${local.goshuin_service_name}-${data.google_project.current.number}.${var.region}.run.app"
  enrichment_worker_email = google_service_account.enrichment_worker.email

  # Internal service-to-service auth (auth-service / goshuin-service -> profile-service).
  # The callers mint an OIDC token for their own service account with this audience; profile-service
  # (INTERNAL_AUTH_AUDIENCE, step 2) must be given exactly the same string. It is taken from the
  # resource's uri, never typed in: Cloud Run services have two URL forms (this "-<hash>-an.a.run.app"
  # one and "-<project number>.<region>.run.app"), and only this one is what the provider reports.
  # No trailing slash. profile-service cannot reference its own uri (dependency cycle), so it reads
  # the same value back through data.google_cloud_run_v2_service.profile_current below, and the
  # check "profile_audience_matches_callers" warns if the two ever differ.
  profile_service_audience = module.profile_service.service_url

  # What profile-service enforces on /internal/**. The enrichment worker is deliberately absent:
  # it only calls goshuin-service. Comma-separated, no spaces.
  profile_internal_allowed_emails = join(",", [
    google_service_account.auth_service.email,
    google_service_account.goshuin_service.email,
  ])

  # Single source of truth for the worker's secrets: injected as env vars below and
  # used in iam.tf to grant the worker access to exactly these secrets (and no others).
  enrichment_worker_secret_env = [
    { name = "GOOGLE_MAPS_API_KEY", secret = "google_maps_api_key", version = "latest" },
    { name = "GEMINI_API_KEY", secret = "gemini_api_key", version = "latest" }
  ]

  common_back_env = [
    { name = "SPRING_PROFILES_ACTIVE", value = var.environment },
    { name = "SPRING_DATASOURCE_USERNAME", value = var.db_username },
    { name = "JWT_EXPIRATION", value = var.jwt_expiration },
    { name = "JWT_REFRESH_EXPIRATION", value = var.jwt_refresh_expiration },
    { name = "APP_CORS_ALLOWED_ORIGINS", value = local.dynamic_cors_list },
    { name = "PROFILE_SERVICE_URL", value = "https://${local.profile_domain}" },
    { name = "AUTH_SERVICE_URL", value = "https://${local.auth_domain}" },
    { name = "GOSHUIN_SERVICE_URL", value = "https://${local.goshuin_domain}" },
  ]

  common_secret_env = [
    { name = "SPRING_DATASOURCE_URL", secret = "db_url", version = "latest" },
    { name = "SPRING_DATASOURCE_PASSWORD", secret = "db_password", version = "latest" },
    { name = "JWT_SECRET", secret = "jwt_secret", version = "latest" },
    { name = "GOOGLE_CLIENT_SECRET", secret = "google_client_secret", version = "latest" }
  ]
}

module "angular_frontend" {
  source          = "./modules/cloud_run"
  service_name    = var.angular_image_name
  region          = var.region
  image           = "${var.gar_location}-docker.pkg.dev/${var.project_id}/${var.angular_gar_repo}/${var.angular_image_name}:latest"
  service_account = google_service_account.cloudrun_runtime.email
  domain_name     = local.front_domain
  env_vars = [
    { name = "NGINX_ENVSUBST_OUTPUT_DIR", value = "/etc/nginx" },
    { name = "NG_APP_AUTH_API_URL", value = "https://${local.auth_domain}" },
    { name = "NG_APP_PROFILE_API_URL", value = "https://${local.profile_domain}" },
    { name = "NG_APP_SOCKET_SERVER_URL", value = "https://${local.socket_domain}" },
    { name = "NG_APP_GOSHUIN_API_URL", value = "https://${local.goshuin_domain}" },
    { name = "NG_APP_TILE_SERVER_URL", value = "https://${local.tiles_domain}" },
  ]
}

module "socket_server" {
  source          = "./modules/cloud_run"
  service_name    = var.socket_image_name
  region          = var.region
  image           = "${var.gar_location}-docker.pkg.dev/${var.project_id}/${var.socket_gar_repo}/${var.socket_image_name}:latest"
  service_account = google_service_account.cloudrun_runtime.email
  domain_name     = local.socket_domain
  env_vars = [
    { name = "NODE_ENV", value = var.environment == "dev" ? "development" : "production" },
    { name = "CORS_DOMAIN", value = local.dynamic_cors_list }
  ]
}

module "auth_service" {
  source          = "./modules/cloud_run"
  service_name    = "tanuki-back-auth-service"
  region          = var.region
  image           = "${var.gar_location}-docker.pkg.dev/${var.project_id}/${var.gar_repository}/auth-service:latest"
  service_account = google_service_account.auth_service.email
  domain_name     = local.auth_domain
  # Revision creation validates secret access, so the bindings must exist first.
  depends_on = [
    google_project_iam_member.service_runtime_roles,
    google_secret_manager_secret_iam_member.service_runtime_secrets,
  ]
  env_vars = concat(local.common_back_env, [
    { name = "GOOGLE_CLIENT_ID", value = var.google_client_id },
    { name = "GOOGLE_REDIRECT_URI", value = var.google_redirect_uri },
    { name = "FRONT_URL", value = var.front_url },
    { name = "PROFILE_AUTH_ENABLED", value = "true" },
    { name = "PROFILE_SERVICE_AUDIENCE", value = local.profile_service_audience }
  ])
  secret_env_vars = local.common_secret_env
}

# profile-service's own URL, read back from Cloud Run. Referencing module.profile_service here would
# make its env depend on its own uri (dependency cycle), so this looks the service up by its literal
# name. It needs the service to exist, which is true for dev and prod; a brand-new environment
# must create profile-service once before this step.
data "google_cloud_run_v2_service" "profile_current" {
  name     = "tanuki-back-profile-service"
  location = var.region
  project  = var.project_id
}

# The audience callers request tokens for and the one profile-service enforces must be the same
# string byte for byte. A check only warns, so also compare the two values in the plan output.
check "profile_audience_matches_callers" {
  assert {
    condition     = data.google_cloud_run_v2_service.profile_current.uri == local.profile_service_audience
    error_message = "profile-service's INTERNAL_AUTH_AUDIENCE does not match the PROFILE_SERVICE_AUDIENCE sent by auth-service and goshuin-service; callers would get 401."
  }
}

module "profile_service" {
  source          = "./modules/cloud_run"
  service_name    = "tanuki-back-profile-service"
  region          = var.region
  image           = "${var.gar_location}-docker.pkg.dev/${var.project_id}/${var.gar_repository}/profile-service:latest"
  service_account = google_service_account.cloudrun_runtime.email
  domain_name     = local.profile_domain
  env_vars = concat(local.common_back_env, [
    { name = "GCP_STORAGE_BUCKET_NAME", value = var.app_storage_bucket_name },
    # With enabled=true the service refuses to start if the audience or emails are empty,
    # so these three are always set together.
    { name = "INTERNAL_AUTH_ENABLED", value = "true" },
    { name = "INTERNAL_AUTH_AUDIENCE", value = data.google_cloud_run_v2_service.profile_current.uri },
    { name = "INTERNAL_AUTH_ALLOWED_EMAIL", value = local.profile_internal_allowed_emails }
  ])
  secret_env_vars = concat(local.common_secret_env, [
    { name = "GCP_STORAGE_CREDENTIALS_JSON", secret = "GCP_STORAGE_CREDENTIALS_JSON", version = "latest" }
  ])
}

module "goshuin_service" {
  source          = "./modules/cloud_run"
  service_name    = local.goshuin_service_name
  region          = var.region
  image           = "${var.gar_location}-docker.pkg.dev/${var.project_id}/${var.gar_repository}/goshuin-service:latest"
  service_account = google_service_account.goshuin_service.email
  domain_name     = local.goshuin_domain
  # Revision creation validates secret access, so the bindings must exist first.
  depends_on = [
    google_project_iam_member.service_runtime_roles,
    google_secret_manager_secret_iam_member.service_runtime_secrets,
  ]
  env_vars = concat(local.common_back_env, [
    { name = "GCP_STORAGE_BUCKET_NAME", value = var.app_storage_bucket_name },
    { name = "ENRICHMENT_TOPIC_NAME", value = google_pubsub_topic.enrichment_requests.name },
    { name = "INTERNAL_AUTH_AUDIENCE", value = local.goshuin_internal_url },
    { name = "INTERNAL_AUTH_ALLOWED_EMAIL", value = local.enrichment_worker_email },
    { name = "PROFILE_AUTH_ENABLED", value = "true" },
    { name = "PROFILE_SERVICE_AUDIENCE", value = local.profile_service_audience }
  ])
  secret_env_vars = local.common_secret_env
}

module "enrichment_worker" {
  source          = "./modules/cloud_run"
  service_name    = "tanuki-enrichment-worker"
  region          = var.region
  image           = "${var.gar_location}-docker.pkg.dev/${var.project_id}/${var.gar_repository}/enrichment-worker:latest"
  service_account = google_service_account.enrichment_worker.email
  # Only Pub/Sub (google_cloud_run_v2_service_iam_member.enrichment_invoker) may call this.
  allow_unauthenticated = false
  # Revision creation validates secret access, so the roles must exist first.
  depends_on = [
    google_project_iam_member.enrichment_worker_roles,
    google_secret_manager_secret_iam_member.enrichment_worker_secrets,
  ]
  env_vars = [
    { name = "ENVIRONMENT", value = var.environment },
    { name = "GCP_PROJECT_ID", value = var.project_id },
    { name = "GOSHUIN_SERVICE_URL", value = local.goshuin_internal_url },
    { name = "GOSHUIN_AUTH_ENABLED", value = "true" }
  ]
  secret_env_vars = local.enrichment_worker_secret_env
}

module "tile_server" {
  source          = "./modules/cloud_run"
  service_name    = "tanuki-tile-server"
  region          = var.region
  image           = "${var.gar_location}-docker.pkg.dev/${var.project_id}/${var.gar_repository}/tanuki-tile-server:latest"
  service_account = google_service_account.cloudrun_runtime.email
  domain_name     = local.tiles_domain
}

module "liquibase_migration" {
  source          = "./modules/cloud_run_job"
  job_name        = "liquibase-migration-${var.environment}"
  region          = var.region
  image           = "${var.gar_location}-docker.pkg.dev/${var.project_id}/${var.gar_repository}/liquibase-migration:latest"
  service_account = google_service_account.cloudrun_runtime.email
  env_vars = [
    { name = "LIQUIBASE_COMMAND_USERNAME", value = var.db_username }
  ]
  secret_env_vars = [
    { name = "LIQUIBASE_COMMAND_URL", secret = "db_url", version = "latest" },
    { name = "LIQUIBASE_COMMAND_PASSWORD", secret = "db_password", version = "latest" }
  ]
}
