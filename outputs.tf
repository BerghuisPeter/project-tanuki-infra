output "enrichment_worker_service_account_email" {
  description = "Identity of the enrichment worker; goshuin-service only accepts internal calls from this email"
  value       = google_service_account.enrichment_worker.email
}

output "goshuin_internal_url" {
  description = "goshuin-service URL used as the OIDC audience (INTERNAL_AUTH_AUDIENCE and the worker's GOSHUIN_SERVICE_URL)"
  value       = local.goshuin_internal_url
}
