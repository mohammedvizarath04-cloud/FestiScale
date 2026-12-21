variable "aws_region" {
  description = "AWS region for the hackathon demo."
  type = string
  default = "us-east-1"
}
variable "project_name" {
  description = "Lowercase resource name prefix."
  type = string
  default = "festiscale"
  validation {
    condition = can(regex("^[a-z][a-z0-9-]{2,20}$", var.project_name))
    error_message = "Use 3–21 lowercase letters, digits or hyphens, starting with a letter."
  }
}
variable "public_website" {
  description = "Publish demo assets using the S3 website endpoint. False keeps S3 private; run the frontend locally."
  type = bool
  default = true
}
variable "budget_email" {
  description = "Optional email for an account-wide $1 AWS Budget."
  type = string
  default = ""
}
