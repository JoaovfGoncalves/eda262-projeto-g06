# ----------------------------------------------------------------------------
# Raiz da Parte 2: só composição. Tudo o que vira recurso está no módulo.
# A raiz decide O QUÊ (grupo, região, partição, metas, teto, contrato, consultas);
# o módulo decide COMO (camadas, catálogo, jobs, Lake Formation, workgroup).
# ----------------------------------------------------------------------------
locals {
  prefixo = "eda262-${var.grupo}"
}

module "lake" {
  source = "./modules/lake"

  prefixo          = local.prefixo
  prefixo_database = replace(local.prefixo, "-", "_")
  sufixo_bucket    = var.sufixo_conta_nos_buckets ? "-${data.aws_caller_identity.atual.account_id}" : ""
  regiao           = var.regiao

  # A raw é o mesmo insumo da Parte 1: lida de parte-1/dados, sem cópia.
  dir_dados = "${path.root}/../../parte-1/dados"
  dir_jobs  = "${path.root}/../jobs"

  chaves_particao_trusted = var.chaves_particao_trusted
  teto_bytes              = var.teto_bytes
  contrato_refined        = var.contrato_refined

  # As consultas publicadas no Athena como named queries, versionadas com a infra.
  consultas = {
    "pergunta-votos-validos-por-regiao"  = file("${path.root}/../consultas/01_pergunta_votos_validos_por_regiao.sql")
    "presidente-2t-por-regiao-2018-2022" = file("${path.root}/../consultas/02_presidente_2t_por_regiao.sql")
    "comparacao-pergunta-na-trusted"     = file("${path.root}/../consultas/05_pergunta_na_trusted.sql")
    "comparacao-recorte-sem-poda"        = file("${path.root}/../consultas/06_recorte_sem_poda.sql")
  }
}
