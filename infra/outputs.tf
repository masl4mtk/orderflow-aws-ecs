output "app_url" {
  description = "URL of the app"
  value       = "https://${var.domain_name}"
}

output "alb_dns_name" {
  description = "DNS name of the load balancer"
  value       = module.alb.alb_dns_name
}

output "ecs_cluster_name" {
  description = "Name of the ECS cluster"
  value       = module.ecs.ecs_cluster_name
}

output "ecs_service_names" {
  description = "Names of the ECS services"
  value       = module.ecs.ecs_service_name
}
