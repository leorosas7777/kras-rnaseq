variable "region" {
  description = "region"
  type        = string
  default     = "us-east-2"
}


variable "project" {
  description = "project"
  type        = string
  default     = "kras-rnaseq"
}

variable "work_retention_days" {
  description = "work_retention_days"
  type        = number
  default     = 7
}

variable "max_vcpus" {
  type    = number
  default = 32 # tope de CPUs simultáneas = tope de gasto por hora
}

variable "compute_type" {
  type    = string
  default = "EC2" # "EC2" = On-Demand.  "SPOT" si algún día tu cuenta lo permite
}


variable "instance_types" {
  description = "Familias de maquinas EC2 que puede usar Batch"
  type        = list(string)
  default     = ["m6id.xlarge", "m6id.2xlarge", "r6id.xlarge", "r6id.2xlarge", "r6id.4xlarge"]
}


variable "root_volume_gb" {
  description = "Tamano del disco de cada maquina de Batch (GB)"
  type        = number
  default     = 200
}
