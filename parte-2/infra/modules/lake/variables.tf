variable "prefixo" {
  description = "Prefixo de todos os recursos (eda262-gNN)."
  type        = string
}

variable "prefixo_database" {
  description = "Prefixo dos databases do Glue (eda262_gNN): só minúsculas, números e _."
  type        = string
}

variable "sufixo_bucket" {
  description = "Sufixo dos nomes de bucket (ex.: -<account_id>) ou vazio."
  type        = string
  default     = ""
}

variable "regiao" {
  description = "Região AWS (vai nos argumentos dos jobs)."
  type        = string
}

variable "dir_dados" {
  description = "Pasta local com dados/raw (o insumo versionado na Parte 1)."
  type        = string
}

variable "dir_jobs" {
  description = "Pasta local com os scripts PySpark dos jobs Glue."
  type        = string
}

variable "chaves_particao_trusted" {
  description = "Chaves de partição da trusted, em ordem."
  type        = list(string)
}

variable "teto_bytes" {
  description = "bytes_scanned_cutoff_per_query do workgroup."
  type        = number
}

variable "contrato_refined" {
  description = "Descrição, dono, atualização e comentário de cada coluna da refined."
  type = object({
    descricao   = string
    dono        = string
    atualizacao = string
    comentarios = map(string)
  })
}

variable "consultas" {
  description = "Named queries a publicar no workgroup: nome => SQL."
  type        = map(string)
  default     = {}
}
