variable "grupo" {
  description = "Identificador do grupo com dois dígitos (gNN)."
  type        = string
  default     = "g06"

  validation {
    condition     = can(regex("^g[0-9]{2}$", var.grupo))
    error_message = "Use o formato gNN, por exemplo g06."
  }
}

variable "regiao" {
  description = "Região AWS do projeto."
  type        = string
  default     = "us-east-1"
}

variable "sufixo_conta_nos_buckets" {
  description = <<-EOT
    Desligado: buckets no padrão exato do guia (eda262-gNN-lake-<camada>).
    Ligado (terraform.tfvars): acrescenta o ID da conta ao nome dos buckets,
    para quando o nome exato já existe em outra conta (BucketAlreadyExists).
  EOT
  type        = bool
  default     = false
}

# ---------------------------------------------------------------------------
# DECISÕES DE ENGENHARIA (DECISOES.md). Cada valor sai de uma medição.
# ---------------------------------------------------------------------------

variable "chaves_particao_trusted" {
  description = <<-EOT
    DECISÃO DE PARTIÇÃO da trusted, em ordem (vira o caminho no S3).
    Candidatas medidas: ["ano_eleicao","cd_cargo"] e ["ano_eleicao","nr_turno","cd_cargo"].
  EOT
  type        = list(string)

  validation {
    condition = (
      length(var.chaves_particao_trusted) > 0
      && try(var.chaves_particao_trusted[0], "") == "ano_eleicao"
      && alltrue([for c in var.chaves_particao_trusted : contains(["ano_eleicao", "nr_turno", "cd_cargo"], c)])
      && length(distinct(var.chaves_particao_trusted)) == length(var.chaves_particao_trusted)
    )
    error_message = "A primeira chave é ano_eleicao (o backfill é por eleição); as demais só entre nr_turno e cd_cargo, sem repetir."
  }
}

variable "meta_bytes_pergunta" {
  description = "DECISÃO DE CUSTO: meta de bytes varridos pela pergunta de negócio (consulta 01, na refined)."
  type        = number

  validation {
    condition     = var.meta_bytes_pergunta > 0
    error_message = "Declare a meta da pergunta (bytes), a partir da medição (DECISOES.md, Custo)."
  }
}

variable "meta_bytes_recorte" {
  description = "DECISÃO DE CUSTO: meta de bytes varridos pelo recorte Presidente 2º turno (consulta 02, na trusted)."
  type        = number

  validation {
    condition     = var.meta_bytes_recorte > 0
    error_message = "Declare a meta do recorte (bytes), a partir da medição (DECISOES.md, Custo)."
  }
}

variable "teto_bytes" {
  description = "DECISÃO DE CUSTO: teto de bytes varridos por consulta no workgroup (o freio)."
  type        = number

  validation {
    condition     = var.teto_bytes >= 10485760
    error_message = "O Athena não aceita teto abaixo de 10.485.760 bytes (10 MiB)."
  }
}

variable "contrato_refined" {
  description = "O contrato da refined no catálogo: o que um consumidor lê antes de escrever o SQL."
  type = object({
    descricao   = string
    dono        = string
    atualizacao = string
    comentarios = map(string)
  })

  validation {
    condition = (
      length(trimspace(var.contrato_refined.descricao)) >= 40
      && trimspace(var.contrato_refined.dono) != ""
      && trimspace(var.contrato_refined.atualizacao) != ""
      && alltrue([for c in values(var.contrato_refined.comentarios) : trimspace(c) != ""])
    )
    error_message = "Contrato da refined: descrição com ao menos 40 caracteres; dono, atualização e comentários preenchidos."
  }
}
