# ----------------------------------------------------------------------------
# Catálogo: schema DECLARADO, nenhum Crawler. Um database por camada, para que
# o Lake Formation conceda acesso por camada (lakeformation.tf).
# ----------------------------------------------------------------------------
resource "aws_glue_catalog_database" "camada" {
  for_each = toset(local.camadas)

  name        = "${var.prefixo_database}_${each.key}"
  description = "Camada ${upper(each.key)} do lake de eleições gerais 2018 e 2022 (TSE) - projeto EDA 2026.2"

  # Criado DEPOIS de o Lake Formation assumir a conta: assim o database não
  # nasce com o acesso automático (IAMAllowedPrincipals) e quem lê o quê é o
  # Lake Formation que decide.
  depends_on = [aws_lakeformation_data_lake_settings.conta]
}

locals {
  parquet = {
    input  = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetInputFormat"
    output = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetOutputFormat"
    serde  = "org.apache.hadoop.hive.ql.io.parquet.serde.ParquetHiveSerDe"
  }

  # Partition projection: o Athena calcula as pastas por regra; o job não
  # registra partição nenhuma e o backfill de uma eleição antiga aparece
  # sozinho. Partição sem pasta no S3 só devolve zero linhas.
  projecao_por_chave = {
    ano_eleicao = { # eleições gerais a cada 4 anos: 2018, 2022, 2026, 2030
      "projection.ano_eleicao.type"     = "integer"
      "projection.ano_eleicao.range"    = "2018,2030"
      "projection.ano_eleicao.interval" = "4"
    }
    nr_turno = {
      "projection.nr_turno.type"  = "integer"
      "projection.nr_turno.range" = "1,2"
    }
    cd_cargo = { # 1 = Presidente, 3 = Governador, 5 = Senador
      "projection.cd_cargo.type"     = "integer"
      "projection.cd_cargo.range"    = "1,5"
      "projection.cd_cargo.interval" = "2"
    }
  }
}

# ---------------------------------------------------------------------------
# RAW: igual à Parte 1. Uma tabela por eleição, porque o leiaute do TSE é um
# contrato por eleição e o OpenCSVSerde lê por posição (DECISOES.md, Partição).
# Todas as colunas string: a raw nunca falha na leitura e não interpreta nada.
# ---------------------------------------------------------------------------
locals {
  schemas_raw = {
    for f in fileset("${path.module}/schemas", "raw_votacao_candidato_munzona_*.json") :
    regex("([0-9]{4})\\.json$", f)[0] => jsondecode(file("${path.module}/schemas/${f}"))
  }
}

resource "aws_glue_catalog_table" "raw" {
  for_each = local.schemas_raw

  name          = "raw_votacao_candidato_munzona_${each.key}"
  database_name = aws_glue_catalog_database.camada["raw"].name
  table_type    = "EXTERNAL_TABLE"
  description   = "RAW: recorte fiel do arquivo do TSE (${each.value.encoding}, separador ';'), só cargos 1, 3 e 5."

  parameters = {
    "classification"         = "csv"
    "skip.header.line.count" = "1"
    "camada"                 = "raw"
    "fonte"                  = each.value.origem
    "encoding_origem"        = each.value.encoding
  }

  storage_descriptor {
    location      = "s3://${aws_s3_bucket.lake["raw"].id}/tse/votacao_candidato_munzona/ano_${each.key}/"
    input_format  = "org.apache.hadoop.mapred.TextInputFormat"
    output_format = "org.apache.hadoop.hive.ql.io.HiveIgnoreKeyTextOutputFormat"

    ser_de_info {
      name                  = "opencsv"
      serialization_library = "org.apache.hadoop.hive.serde2.OpenCSVSerde"
      parameters = {
        "separatorChar" = ";"
        "quoteChar"     = "\""
        "escapeChar"    = "\\"
      }
    }

    dynamic "columns" {
      for_each = each.value.colunas
      content {
        name = lower(columns.value)
        type = "string"
      }
    }
  }
}

# ---------------------------------------------------------------------------
# TRUSTED: mesmo grão, chave e 15 colunas da Parte 1, agora em Parquet + Snappy,
# particionada. As colunas de partição saem dos arquivos e passam a morar no
# caminho (ano_eleicao=.../cd_cargo=...), como no Exercício 04.
# ---------------------------------------------------------------------------
locals {
  colunas_trusted = [
    { nome = "ano_eleicao", tipo = "int", comentario = "Chave. Ano da eleição geral (2018 ou 2022)." },
    { nome = "nr_turno", tipo = "int", comentario = "Chave. 1 ou 2." },
    { nome = "dt_eleicao", tipo = "date", comentario = "Data do turno da eleição geral (eleições suplementares ficam de fora)." },
    { nome = "cd_cargo", tipo = "int", comentario = "Chave. 1 = Presidente, 3 = Governador, 5 = Senador." },
    { nome = "ds_cargo", tipo = "string", comentario = "PRESIDENTE | GOVERNADOR | SENADOR (normalizado a partir de cd_cargo)." },
    { nome = "regiao", tipo = "string", comentario = "N | NE | CO | SE | S | EX (exterior). Derivada de sg_uf." },
    { nome = "sg_uf", tipo = "string", comentario = "Chave. UF da zona; ZZ = exterior." },
    { nome = "cd_municipio", tipo = "int", comentario = "Chave. Código TSE do município." },
    { nome = "nm_municipio", tipo = "string", comentario = "Nome do município (UTF-8)." },
    { nome = "nr_zona", tipo = "int", comentario = "Chave. Número da zona eleitoral." },
    { nome = "sq_candidato", tipo = "bigint", comentario = "Chave. Sequencial do candidato no TSE (estável dentro da eleição)." },
    { nome = "nr_candidato", tipo = "int", comentario = "Número de urna (não é chave: repete entre UFs e anos)." },
    { nome = "nm_urna_candidato", tipo = "string", comentario = "Nome de urna." },
    { nome = "sg_partido", tipo = "string", comentario = "Sigla do partido; nulo quando o TSE manda #NE#/#NULO#." },
    { nome = "qt_votos_validos", tipo = "bigint", comentario = "Medida. Votos nominais válidos (sem brancos, nulos e anulados)." },
  ]
  tipo_trusted       = { for c in local.colunas_trusted : c.nome => c }
  colunas_dados_trus = [for c in local.colunas_trusted : c if !contains(var.chaves_particao_trusted, c.nome)]

  local_trusted = "s3://${aws_s3_bucket.lake["trusted"].id}/votos_validos_zona"
  template_trusted = join("/", concat(
    [local.local_trusted],
    [for k in var.chaves_particao_trusted : "${k}=$${${k}}"],
  ))
}

resource "aws_glue_catalog_table" "trusted" {
  name          = "votos_validos_zona"
  database_name = aws_glue_catalog_database.camada["trusted"].name
  table_type    = "EXTERNAL_TABLE"
  description   = "TRUSTED: votos válidos por candidato e zona eleitoral, Presidente/Governador/Senador, 2018 e 2022, 1º e 2º turnos. Parquet particionado."

  parameters = merge(
    {
      "classification"            = "parquet"
      "parquet.compression"       = "SNAPPY"
      "camada"                    = "trusted"
      "grao"                      = "1 linha = votos válidos de 1 candidato, em 1 zona eleitoral de 1 município, em 1 turno, para 1 cargo, em 1 eleição (ano)"
      "chave_primaria"            = "ano_eleicao,nr_turno,cd_cargo,sg_uf,cd_municipio,nr_zona,sq_candidato"
      "medida"                    = "qt_votos_validos (aditiva em todas as dimensões)"
      "produzida_por"             = aws_glue_job.trusted.name
      "projection.enabled"        = "true"
      "storage.location.template" = "${local.template_trusted}/"
    },
    merge([for k in var.chaves_particao_trusted : local.projecao_por_chave[k]]...),
  )

  dynamic "partition_keys" {
    for_each = var.chaves_particao_trusted
    content {
      name    = partition_keys.value
      type    = local.tipo_trusted[partition_keys.value].tipo
      comment = local.tipo_trusted[partition_keys.value].comentario
    }
  }

  storage_descriptor {
    location      = "${local.local_trusted}/"
    input_format  = local.parquet.input
    output_format = local.parquet.output

    ser_de_info {
      name                  = "parquet"
      serialization_library = local.parquet.serde
    }

    dynamic "columns" {
      for_each = local.colunas_dados_trus
      content {
        name    = columns.value.nome
        type    = columns.value.tipo
        comment = columns.value.comentario
      }
    }
  }
}

# ---------------------------------------------------------------------------
# REFINED: a resposta pronta da pergunta de negócio. Grão: 1 linha por
# (ano, turno, cargo, região, partido, candidato a Presidente), com os votos
# válidos somados. Percentual e ranking ficam na consulta 01, no Athena, para
# o resultado bater exatamente com o da Parte 1. Particionada por eleição.
# O contrato (descrição, dono, atualização, comentários) vem da raiz.
# ---------------------------------------------------------------------------
locals {
  colunas_refined = [
    { nome = "nr_turno", tipo = "int" },
    { nome = "cd_cargo", tipo = "int" },
    { nome = "ds_cargo", tipo = "string" },
    { nome = "regiao", tipo = "string" },
    { nome = "sg_partido", tipo = "string" },
    { nome = "candidato_presidente", tipo = "string" },
    { nome = "votos_validos", tipo = "bigint" },
  ]
  local_refined = "s3://${aws_s3_bucket.lake["refined"].id}/votos_regiao"
}

resource "aws_glue_catalog_table" "refined" {
  name          = "votos_regiao"
  database_name = aws_glue_catalog_database.camada["refined"].name
  table_type    = "EXTERNAL_TABLE"
  description   = var.contrato_refined.descricao

  parameters = merge(
    {
      "classification"            = "parquet"
      "parquet.compression"       = "SNAPPY"
      "camada"                    = "refined"
      "grao"                      = "1 linha = votos válidos de 1 partido (e, para Presidente, 1 candidato) em 1 região, 1 turno, 1 cargo, 1 eleição (ano)"
      "chave_primaria"            = "ano_eleicao,nr_turno,cd_cargo,regiao,sg_partido,candidato_presidente"
      "dono"                      = var.contrato_refined.dono
      "atualizacao"               = var.contrato_refined.atualizacao
      "produzida_por"             = aws_glue_job.refined.name
      "projection.enabled"        = "true"
      "storage.location.template" = "${local.local_refined}/ano_eleicao=$${ano_eleicao}/"
    },
    local.projecao_por_chave["ano_eleicao"],
  )

  partition_keys {
    name    = "ano_eleicao"
    type    = "int"
    comment = "Ano da eleição geral (2018 ou 2022)."
  }

  storage_descriptor {
    location      = "${local.local_refined}/"
    input_format  = local.parquet.input
    output_format = local.parquet.output

    ser_de_info {
      name                  = "parquet"
      serialization_library = local.parquet.serde
    }

    dynamic "columns" {
      for_each = local.colunas_refined
      content {
        name    = columns.value.nome
        type    = columns.value.tipo
        comment = var.contrato_refined.comentarios[columns.value.nome]
      }
    }
  }

  lifecycle {
    precondition {
      condition     = alltrue([for c in local.colunas_refined : contains(keys(var.contrato_refined.comentarios), c.nome)])
      error_message = "contrato_refined.comentarios precisa de um comentário para cada coluna da refined."
    }
  }
}
