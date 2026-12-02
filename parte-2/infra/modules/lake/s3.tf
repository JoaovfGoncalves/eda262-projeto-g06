# ----------------------------------------------------------------------------
# Armazenamento: um bucket por camada (raw, trusted, refined), um para os
# resultados do Athena e um para os jobs (scripts PySpark e relatórios de
# conferência). Nomes no padrão eda262-gNN-<recurso> do guia.
# Um bucket por camada é o que permite registrar cada camada no Lake Formation
# como um local próprio (lakeformation.tf); scripts e relatórios ficam fora
# das camadas para não aparecerem como dado.
# ----------------------------------------------------------------------------
locals {
  camadas = ["raw", "trusted", "refined"]

  buckets = merge(
    { for c in local.camadas : c => "${var.prefixo}-lake-${c}${var.sufixo_bucket}" },
    {
      resultados = "${var.prefixo}-athena-resultados${var.sufixo_bucket}"
      jobs       = "${var.prefixo}-glue-jobs${var.sufixo_bucket}"
    },
  )
}

resource "aws_s3_bucket" "lake" {
  for_each = local.buckets

  bucket = each.value
  # destroy é critério de aceite: sem force_destroy um bucket com objetos
  # (os Parquet que os jobs gravam) não é apagado e vira recurso órfão.
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "lake" {
  for_each = aws_s3_bucket.lake

  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "lake" {
  for_each = aws_s3_bucket.lake

  bucket = each.value.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}
