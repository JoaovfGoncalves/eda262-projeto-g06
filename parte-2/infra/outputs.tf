# Contrato: o verificacao/verifica.sh e os scripts leem estes nomes.
output "bucket_raw" { value = module.lake.bucket_raw }
output "bucket_trusted" { value = module.lake.bucket_trusted }
output "bucket_refined" { value = module.lake.bucket_refined }
output "bucket_resultados" { value = module.lake.bucket_resultados }
output "bucket_jobs" { value = module.lake.bucket_jobs }

output "database_raw" { value = module.lake.database_raw }
output "database_trusted" { value = module.lake.database_trusted }
output "database_refined" { value = module.lake.database_refined }

output "tabelas_raw" { value = module.lake.tabelas_raw }
output "tabela_trusted" { value = module.lake.tabela_trusted }
output "tabela_refined" { value = module.lake.tabela_refined }

output "job_trusted" { value = module.lake.job_trusted }
output "job_refined" { value = module.lake.job_refined }

output "workgroup_name" { value = module.lake.workgroup_name }
output "teto_bytes" { value = module.lake.teto_bytes }

output "papel_painel" { value = module.lake.papel_painel }
output "papel_analista" { value = module.lake.papel_analista }

output "chaves_particao_trusted" { value = var.chaves_particao_trusted }
output "meta_bytes_pergunta" { value = var.meta_bytes_pergunta }
output "meta_bytes_recorte" { value = var.meta_bytes_recorte }

output "objetos_carregados" { value = module.lake.objetos_carregados }
