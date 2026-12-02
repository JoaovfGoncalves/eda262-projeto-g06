# ----------------------------------------------------------------------------
# Lake Formation: permissão POR CAMADA (Exercício 06).
#
#                 raw          trusted        refined
#   painel         -              -           lê     (redação: só a resposta pronta)
#   analista       -             lê           lê     (analista de dados: o detalhe por zona)
#   admin/job     tudo          tudo          tudo   (quem aplica; o job grava direto no S3)
#
# Quem decide é o Lake Formation, não o IAM: os perfis não têm nenhuma
# permissão de S3 nas camadas; leem só com a credencial que o Lake Formation
# vende (GetDataAccess) para a tabela concedida.
# ----------------------------------------------------------------------------
data "aws_caller_identity" "eu" {}

data "aws_iam_session_context" "eu" {
  arn = data.aws_caller_identity.eu.arn
}

# Os administradores que a conta já tem. Somamos quem aplica a eles, em vez de
# substituir a lista: a stack não pode tirar o acesso de ninguém na conta do
# avaliador. (O deploy.sh guarda as configurações de antes e o destroy.sh as
# devolve, porque o destroy deste recurso zera as configurações da conta.)
data "aws_lakeformation_data_lake_settings" "antes" {}

resource "aws_lakeformation_data_lake_settings" "conta" {
  admins = distinct(concat(
    tolist(data.aws_lakeformation_data_lake_settings.antes.admins),
    [data.aws_iam_session_context.eu.issuer_arn],
  ))
  # Sem os blocos create_*_default_permissions: database e tabela novos NÃO
  # ganham acesso automático (IAMAllowedPrincipals). Quem lê o quê é concedido
  # abaixo, de propósito.

  lifecycle {
    # Depois do 1º apply quem aplica já está na lista lida pelo data source;
    # ignorar a ordem evita diff perpétuo.
    ignore_changes = [admins]
  }
}

# ------------------------------------------------------------------ registro das camadas
# O papel que o Lake Formation assume para ler, em nome de quem consulta, os
# buckets registrados.
resource "aws_iam_role" "lf" {
  name = "${var.prefixo}-lakeformation"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lakeformation.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "lf" {
  name = "camadas-rw"
  role = aws_iam_role.lf.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = [for c in local.camadas : "${aws_s3_bucket.lake[c].arn}/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = [for c in local.camadas : aws_s3_bucket.lake[c].arn]
      },
    ]
  })
}

resource "aws_lakeformation_resource" "camada" {
  for_each = toset(local.camadas)

  arn        = aws_s3_bucket.lake[each.key].arn
  role_arn   = aws_iam_role.lf.arn
  depends_on = [aws_iam_role_policy.lf, aws_lakeformation_data_lake_settings.conta]
}

# ------------------------------------------------------------------ os dois perfis de consumo
# O IAM dá só: o workgroup, ler o catálogo, pedir credencial ao Lake Formation
# e gravar o resultado da consulta. Nenhum S3 nas camadas.
resource "aws_iam_policy" "consumo" {
  name = "${var.prefixo}-consumo"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["athena:StartQueryExecution", "athena:GetQueryExecution", "athena:GetQueryResults", "athena:StopQueryExecution", "athena:GetWorkGroup"]
        Resource = [aws_athena_workgroup.lake.arn]
      },
      {
        Effect   = "Allow"
        Action   = ["glue:GetDatabase", "glue:GetDatabases", "glue:GetTable", "glue:GetTables", "glue:GetPartition", "glue:GetPartitions"]
        Resource = ["*"]
      },
      {
        Effect   = "Allow"
        Action   = ["lakeformation:GetDataAccess"]
        Resource = ["*"]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:AbortMultipartUpload"]
        Resource = ["${aws_s3_bucket.lake["resultados"].arn}/*"]
      },
      # GetBucketLocation não carrega s3:prefix: com a condição do ListBucket ele
      # nunca passaria e o Athena recusaria a consulta antes de começar
      # ("Unable to verify/create output bucket") — achado do Exercício 06.
      {
        Effect   = "Allow"
        Action   = ["s3:GetBucketLocation", "s3:ListBucket"]
        Resource = [aws_s3_bucket.lake["resultados"].arn]
      },
    ]
  })
}

resource "aws_iam_role" "perfil" {
  for_each = toset(["painel", "analista"])

  name        = "${var.prefixo}-${each.key}"
  description = each.key == "painel" ? "Redação: lê só a refined." : "Analista de dados: lê trusted e refined."
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.eu.account_id}:root" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "perfil" {
  for_each = aws_iam_role.perfil

  role       = each.value.name
  policy_arn = aws_iam_policy.consumo.arn
}

# ------------------------------------------------------------------ permissão por camada
locals {
  # perfil => camadas que ele lê
  matriz = {
    painel   = ["refined"]
    analista = ["trusted", "refined"]
  }
  tabela_da_camada = {
    trusted = aws_glue_catalog_table.trusted.name
    refined = aws_glue_catalog_table.refined.name
  }
  concessoes = merge([
    for p, cs in local.matriz : { for c in cs : "${p}-${c}" => { perfil = p, camada = c } }
  ]...)
}

resource "aws_lakeformation_permissions" "ver_database" {
  for_each = local.concessoes

  principal   = aws_iam_role.perfil[each.value.perfil].arn
  permissions = ["DESCRIBE"]

  database {
    name = aws_glue_catalog_database.camada[each.value.camada].name
  }
}

resource "aws_lakeformation_permissions" "ler_tabela" {
  for_each = local.concessoes

  principal   = aws_iam_role.perfil[each.value.perfil].arn
  permissions = ["SELECT", "DESCRIBE"]

  table {
    database_name = aws_glue_catalog_database.camada[each.value.camada].name
    name          = local.tabela_da_camada[each.value.camada]
  }
}
