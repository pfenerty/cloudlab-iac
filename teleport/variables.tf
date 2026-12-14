variable "state_bucket" {
  type        = string
  description = "The Cloud Storage bucket holding the main root's state (the bucket in ../backend.hcl). This root reads its teleport_inputs output."
}

variable "state_prefix" {
  type        = string
  default     = "cloudlab"
  description = "The main root's state prefix in state_bucket."
}
