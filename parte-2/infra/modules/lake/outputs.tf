output "bucket_raw" { value = aws_s3_bucket.lake["raw"].id }
output "bucket_trusted" { value = aws_s3_bucket.lake["trusted"].id }
output "bucket_refined" { value = aws_s3_bucket.lake["refined"].id }
output "bucket_resultados" { value = aws_s3_bucket.lake["resultados"].id }
output "bucket_jobs" { value = aws_s3_bucket.lake["jobs"].id }

output "database_raw" { value = aws_glue_catalog_database.camada["raw"].name }
output "database_trusted" { value = aws_glue_catalog_database.camada["trusted"].name }
output "database_refined" { value = aws_glue_catalog_database.camada["refined"].name }

output "tabelas_raw" { value = [for t in aws_glue_catalog_table.raw : t.name] }
output "tabela_trusted" { value = aws_glue_catalog_table.trusted.name }
output "tabela_refined" { value = aws_glue_catalog_table.refined.name }

output "job_trusted" { value = aws_glue_job.trusted.name }
output "job_refined" { value = aws_glue_job.refined.name }

output "workgroup_name" { value = aws_athena_workgroup.lake.name }
output "teto_bytes" { value = aws_athena_workgroup.lake.configuration[0].bytes_scanned_cutoff_per_query }

output "papel_painel" { value = aws_iam_role.perfil["painel"].arn }
output "papel_analista" { value = aws_iam_role.perfil["analista"].arn }

output "objetos_carregados" { value = { raw = length(aws_s3_object.raw) } }
