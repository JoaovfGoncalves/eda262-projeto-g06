# ----------------------------------------------------------------------------
# Pouso da RAW: os CSV do TSE versionados em parte-1/dados/raw (o mesmo insumo
# da Parte 1, sem cópia). A chave no S3 espelha o caminho local.
#
# Este pouso é idempotente: cada objeto tem chave fixa e source_hash = md5 do
# arquivo local, guardado no state; um segundo apply não reenvia nem duplica
# nada. Não usamos etag: acima de ~5 MB o provider envia em multipart e o ETag
# do S3 deixa de ser o md5 do arquivo ("...-4"), o que reenviaria os CSV
# grandes (BA, MG, SP...) em todo apply.
#
# A trusted e a refined NÃO são mais carregadas daqui: na Parte 2 elas são
# produzidas pelos jobs Glue (jobs.tf), a partir da raw que está no S3.
# ----------------------------------------------------------------------------
locals {
  dir_raw      = "${var.dir_dados}/raw"
  arquivos_raw = fileset(local.dir_raw, "tse/votacao_candidato_munzona/ano_*/*.csv*")
}

resource "aws_s3_object" "raw" {
  for_each = local.arquivos_raw

  bucket       = aws_s3_bucket.lake["raw"].id
  key          = each.value
  source       = "${local.dir_raw}/${each.value}"
  source_hash  = filemd5("${local.dir_raw}/${each.value}")
  content_type = "text/csv; charset=iso-8859-1"
}
