# ----------------------------------------------------------------------------
# Ingestão: dois jobs Glue (PySpark), como nos Exercícios 05 e 06.
#
#   eda262-gNN-trusted   raw (CSV do TSE)  -> trusted (Parquet particionado)
#   eda262-gNN-refined   trusted           -> refined (Parquet, por eleição)
#
# Idempotência: os dois gravam com partitionOverwriteMode=dynamic, ou seja,
# trocam SÓ as pastas de partição que o run escreve. Rodar de novo com a mesma
# entrada reescreve as mesmas pastas com o mesmo conteúdo; nada se acumula.
#
# Backfill: --ANOS escolhe as eleições (todos | 2018 | 2022 | 2018,2022) e
# --FILTRO restringe a uma partição (ex.: cd_cargo=3). Partição fora do
# recorte do run não é tocada.
#
# Os jobs leem e gravam DIRETO no S3 (não passam pelo catálogo), então o Lake
# Formation não se aplica a eles; o IAM abaixo limita o que podem tocar.
# ----------------------------------------------------------------------------
locals {
  scripts = toset(["trusted_votos.py", "refined_votos.py"])
}

resource "aws_s3_object" "script" {
  for_each = local.scripts

  bucket = aws_s3_bucket.lake["jobs"].id
  key    = "scripts/${each.key}"
  source = "${var.dir_jobs}/${each.key}"
  # mudou o script, o apply sobe de novo
  etag = filemd5("${var.dir_jobs}/${each.key}")
}

# O contrato posicional da raw (o mesmo JSON que declara as tabelas raw no
# catalogo.tf): o job lê os CSV pela posição com estes nomes, e uma eleição
# nova entra no "--ANOS todos" só quando o contrato dela existir.
resource "aws_s3_object" "schema" {
  for_each = fileset("${path.module}/schemas", "raw_votacao_candidato_munzona_*.json")

  bucket       = aws_s3_bucket.lake["jobs"].id
  key          = "schemas/${each.value}"
  source       = "${path.module}/schemas/${each.value}"
  etag         = filemd5("${path.module}/schemas/${each.value}")
  content_type = "application/json"
}

resource "aws_iam_role" "job" {
  name = "${var.prefixo}-glue-job"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "glue.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "job_glue" {
  role       = aws_iam_role.job.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSGlueServiceRole"
}

# Lê a raw e os scripts; lê e grava trusted, refined e os relatórios. Nada mais.
resource "aws_iam_role_policy" "job_s3" {
  name = "camadas"
  role = aws_iam_role.job.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation"]
        Resource = [for b in ["raw", "trusted", "refined", "jobs"] : aws_s3_bucket.lake[b].arn]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["${aws_s3_bucket.lake["raw"].arn}/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = [for b in ["trusted", "refined", "jobs"] : "${aws_s3_bucket.lake[b].arn}/*"]
      },
    ]
  })
}

# Logs dos jobs em grupos NOSSOS, criados e destruídos pelo Terraform. Sem isto
# o Glue cria sozinho /aws-glue/jobs/{output,error,logs-v2}: grupos da conta,
# sem prefixo nem tags, que sobram depois do destroy (órfãos). O prefixo
# /aws-glue/ é o que a política AWSGlueServiceRole deixa o job escrever.
locals {
  log_prefixo = "/aws-glue/jobs/${var.prefixo}"
}

resource "aws_cloudwatch_log_group" "job" {
  for_each = toset(["output", "error", "logs-v2"])

  name              = "${local.log_prefixo}/${each.key}"
  retention_in_days = 7
}

locals {
  argumentos_comuns = {
    "--BUCKET_RAW"          = aws_s3_bucket.lake["raw"].id
    "--BUCKET_TRUSTED"      = aws_s3_bucket.lake["trusted"].id
    "--BUCKET_REFINED"      = aws_s3_bucket.lake["refined"].id
    "--BUCKET_JOBS"         = aws_s3_bucket.lake["jobs"].id
    "--ANOS"                = "todos"
    "--FILTRO"              = "nenhum"
    "--job-language"        = "python"
    "--job-bookmark-option" = "job-bookmark-disable"
    # stdout/stderr do driver -> <prefixo>/output e <prefixo>/error
    "--custom-logGroup-prefix" = local.log_prefixo
    # log contínuo (padrão no Glue 4.0) -> <prefixo>/logs-v2
    "--enable-continuous-cloudwatch-log" = "true"
    "--continuous-log-logGroup"          = aws_cloudwatch_log_group.job["logs-v2"].name
  }
}

# 2 workers G.1X = 2 DPU. Timeout de 15 min: teto de custo se algo travar.
resource "aws_glue_job" "trusted" {
  name              = "${var.prefixo}-trusted"
  description       = "raw (CSV do TSE) -> trusted (Parquet particionado). Idempotente; backfill por --ANOS/--FILTRO."
  role_arn          = aws_iam_role.job.arn
  glue_version      = "4.0"
  worker_type       = "G.1X"
  number_of_workers = 2
  timeout           = 15
  max_retries       = 0

  command {
    name            = "glueetl"
    python_version  = "3"
    script_location = "s3://${aws_s3_bucket.lake["jobs"].id}/${aws_s3_object.script["trusted_votos.py"].key}"
  }

  # A partição (DECISÃO) chega ao script como argumento: o layout está no Terraform.
  default_arguments = merge(local.argumentos_comuns, {
    "--CHAVES" = join(",", var.chaves_particao_trusted)
  })

  depends_on = [aws_iam_role_policy.job_s3, aws_iam_role_policy_attachment.job_glue, aws_s3_object.schema, aws_cloudwatch_log_group.job]
}

resource "aws_glue_job" "refined" {
  name              = "${var.prefixo}-refined"
  description       = "trusted -> refined (votos válidos por região, Parquet por eleição). Idempotente; backfill por --ANOS."
  role_arn          = aws_iam_role.job.arn
  glue_version      = "4.0"
  worker_type       = "G.1X"
  number_of_workers = 2
  timeout           = 15
  max_retries       = 0

  command {
    name            = "glueetl"
    python_version  = "3"
    script_location = "s3://${aws_s3_bucket.lake["jobs"].id}/${aws_s3_object.script["refined_votos.py"].key}"
  }

  default_arguments = local.argumentos_comuns

  depends_on = [aws_iam_role_policy.job_s3, aws_iam_role_policy_attachment.job_glue, aws_cloudwatch_log_group.job]
}
