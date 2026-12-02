output "bucket_name" {
  value = aws_s3_bucket.main.bucket
}

output "job_queue_name" {
  value = aws_batch_job_queue.main.name
}

output "batch_job_role_arn" {
  value = aws_iam_role.batch_job.arn
}


output "nextflow_head_role_arn" {
  value = aws_iam_role.nextflow_head.arn
}

output "head_job_definition" {
  value = aws_batch_job_definition.nextflow_head.name
}
