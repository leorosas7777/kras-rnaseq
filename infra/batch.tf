# =====================================================================
# 1. RED: leer la VPC y subredes que ya existen (no crea nada)
# =====================================================================
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

# =====================================================================
# 2. FIREWALL: salida libre, entrada cerrada
# =====================================================================
resource "aws_security_group" "batch" {
  name        = "${var.project}-batch"
  description = "Batch: solo trafico de salida"
  vpc_id      = data.aws_vpc.default.id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# =====================================================================
# 3. COMPUTE ENVIRONMENT: cómo se rentan las máquinas
#    Nota: esta cuenta prohíbe Spot y launch templates (SCP),
#    por eso usamos On-Demand y el disco por defecto.
# =====================================================================
resource "aws_batch_compute_environment" "main" {
  name = "${var.project}-${lower(var.compute_type)}" # quedará "kras-rnaseq-ec2"
  type = "MANAGED"

  compute_resources {
    # Tipo de máquina: "EC2" (On-Demand) o "SPOT" (bloqueado en esta cuenta)
    type = var.compute_type

    # Estrategia: Spot usa la suya; On-Demand busca la más barata que quepa
    allocation_strategy = var.compute_type == "SPOT" ? "SPOT_CAPACITY_OPTIMIZED" : "BEST_FIT_PROGRESSIVE"

    min_vcpus     = 0                  # sin trabajos = cero máquinas = cero costo
    max_vcpus     = var.max_vcpus      # tope de CPUs simultáneas
    instance_type = var.instance_types # tipos de máquina (variables.tf)

    subnets            = data.aws_subnets.default.ids
    security_group_ids = [aws_security_group.batch.id]
    instance_role      = aws_iam_instance_profile.ecs_instance.arn
  }

  # Crear el nuevo antes de borrar el viejo (la cola lo está usando)
  lifecycle {
    create_before_destroy = true
  }
}

# =====================================================================
# 4. JOB QUEUE: la fila donde Nextflow deja los trabajos
# =====================================================================
resource "aws_batch_job_queue" "main" {
  name     = "${var.project}-queue"
  state    = "ENABLED"
  priority = 1

  compute_environment_order {
    order               = 1
    compute_environment = aws_batch_compute_environment.main.arn
  }
}



# --- Job definition for the Nextflow head job (the orchestrator) ---
resource "aws_batch_job_definition" "nextflow_head" {
  name = "${var.project}-nextflow-head"
  type = "container"

  # Batch expects container settings as a JSON string
  container_properties = jsonencode({
    image      = "nextflow/nextflow:26.10.5"   # same version as the laptop
    jobRoleArn = aws_iam_role.nextflow_head.arn                           # head role: AWS renews its credentials automatically

    resourceRequirements = [
      { type = "VCPU",   value = "2" },
      { type = "MEMORY", value = "6144" }       # MiB, as a string: 6 GB = 6144
    ]

    environment = [
      # Store the -resume cache in S3 so each new head job can pick up where the last one stopped
      { name = "NXF_CLOUDCACHE_PATH", value = "s3://${aws_s3_bucket.main.bucket}/nf-cache" },
      # Cap Java heap below container memory to avoid an out-of-memory kill
      { name = "NXF_OPTS", value = "-Xms1g -Xmx4g" }
    ]

    # Default command: a harmless smoke test; real runs override it at submit time
    command = ["nextflow", "info"]
  })
}
