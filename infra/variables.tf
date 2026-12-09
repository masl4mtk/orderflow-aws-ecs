variable "image_tag" {
  description = "Tag of the images in ECR"
  type        = string
}

variable "environment" {
  description = "Environment name, used in tags"
  type        = string
  default     = "production"
}

variable "domain_name" {
  description = "Domain name"
  type        = string
}
