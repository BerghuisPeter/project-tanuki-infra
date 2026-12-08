output "enrichment_worker_service_account_email" {
  description = "Identity of the enrichment worker; goshuin-service only accepts internal calls from this email"
  value       = google_service_account.enrichment_worker.email
}

output "deployer_service_account_email" {
  description = "Identity for app-repo CI/CD to deploy as (push images, deploy Cloud Run revisions)"
  value       = google_service_account.deployer.email
}

output "auth_service_service_account_email" {
  description = "Runtime identity of auth-service; goes into profile-service's INTERNAL_AUTH_ALLOWED_EMAIL (step 2)"
  value       = google_service_account.auth_service.email
}

output "goshuin_service_service_account_email" {
  description = "Runtime identity of goshuin-service; goes into profile-service's INTERNAL_AUTH_ALLOWED_EMAIL (step 2)"
  value       = google_service_account.goshuin_service.email
}

output "profile_service_audience" {
  description = "OIDC audience auth-service and goshuin-service request tokens for; profile-service's INTERNAL_AUTH_AUDIENCE must equal it"
  value       = local.profile_service_audience
}

output "goshuin_internal_url" {
  description = "goshuin-service URL used as the OIDC audience (INTERNAL_AUTH_AUDIENCE and the worker's GOSHUIN_SERVICE_URL)"
  value       = local.goshuin_internal_url
}
