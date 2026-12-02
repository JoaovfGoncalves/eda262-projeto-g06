# eda262-projeto-g06 — Lake de resultados eleitorais

Projeto da disciplina Engenharia de Dados (CESAR School, 2026.2), grupo **g06**.

**Pergunta de negócio (descritiva).** Como os votos válidos para Presidente, Governador e Senador se distribuíram em cada região do Brasil (N, NE, CO, SE, S e exterior), no 1º e no 2º turno das eleições gerais de 2018 e 2022?

**Fonte.** Portal de Dados Abertos do TSE, conjunto *Votação nominal por município e zona* (`votacao_candidato_munzona_<ano>.zip`).

As decisões (grão, chave, partição, formato, custo, ingestão, Lake Formation), com os números medidos, estão em [DECISOES.md](DECISOES.md).

## Arquitetura da Parte 2 (AV2)

```
 parte-1/dados/raw (CSV do TSE, versionado, o mesmo insumo da Parte 1)
        │ aws_s3_object (Terraform)
        ▼
 ┌──────────────────── Terraform · módulo "lake" (workspace av2) ─────────────────────────┐
 │ S3 eda262-g06-lake-raw-<conta>       CSV por eleição   → Glue DB eda262_g06_raw        │
 │        │ Glue job eda262-g06-trusted   (--ANOS, --FILTRO; overwrite dinâmico)           │
 │        ▼                                                                               │
 │ S3 eda262-g06-lake-trusted-<conta>   Parquet+Snappy, ano_eleicao/nr_turno/cd_cargo     │
 │                                                        → Glue DB eda262_g06_trusted    │
 │        │ Glue job eda262-g06-refined   (--ANOS; recalcula a eleição inteira)           │
 │        ▼                                                                               │
 │ S3 eda262-g06-lake-refined-<conta>   Parquet+Snappy, ano_eleicao                       │
 │                                                        → Glue DB eda262_g06_refined    │
 │ Lake Formation: buckets registrados; painel → refined; analista → trusted + refined    │
 │ Athena workgroup eda262-g06-wg (teto 10 MiB, config imposta, named queries)            │
 │ CloudWatch Logs /aws-glue/jobs/eda262-g06/* (logs dos jobs)                            │
 └────────────────────────────────────────────────────────────────────────────────────────┘
 Backend remoto: S3 eda262-g06-tfstate-<conta> + DynamoDB eda262-g06-tflock (parte-2/bootstrap)
```

Todo recurso leva as tags `turma=eda262`, `grupo=g06`, `projeto=engenharia-de-dados` (via `default_tags`). Nenhum Crawler: os schemas são declarados e as partições usam *partition projection*. Os buckets levam o ID da conta no fim do nome (decisão 13 do DECISOES.md).

## Estrutura

```
parte-2/                 Parte 2 (AV2), evolução copiada da parte-1
  bootstrap/             backend remoto (S3 + DynamoDB), state local
  infra/                 raiz Terraform: backend s3, workspace av2, módulo, terraform.tfvars (decisões)
    modules/lake/        buckets, carga da raw, catálogo, jobs Glue, Lake Formation, Athena, logs
      schemas/           contrato posicional da raw por eleição (Terraform e job leem o mesmo)
  jobs/                  trusted_votos.py, refined_votos.py (PySpark, Glue 4.0)
  consultas/             01–06 + executar.sh (mede bytes e US$)
  scripts/               deploy.sh, rodar-jobs.sh, como.sh, destroy.sh
parte-1/                 Parte 1 (AV1), entregue na tag av1-entrega
  dados/                 preparar_dados.py + raw/ e trusted/ (versionados; a Parte 2 lê esta raw)
verificacao/             verifica.sh (aceite da Parte 2), verifica_parte-1.sh, lib_athena.sh
evidencias/              Parte 1 na raiz; Parte 2 em evidencias/parte-2/
DECISOES.md              decisões das Partes 1 e 2 com números medidos
```

## Pré-requisitos

- Terraform ≥ 1.5, AWS CLI v2, `jq`, Python ≥ 3.9 (só biblioteca padrão), bash.
- **Credencial de usuário ou papel IAM, não root.** O root não pode ser administrador do Lake Formation, e o `deploy.sh` recusa essa credencial. A identidade precisa de permissão para S3, Glue, Athena, DynamoDB, IAM (papéis e políticas `eda262-g06-*`), Lake Formation, CloudWatch Logs e STS (`AssumeRole`, usado pelo `verifica.sh` para testar os perfis).
- Região **us-east-1**, definida em um só lugar: `parte-2/infra/terraform.tfvars`. Os scripts leem a região desse arquivo e **ignoram** `AWS_REGION`/`AWS_DEFAULT_REGION` do terminal. Todos os comandos saem da **raiz do repositório**.

```bash
aws sts get-caller-identity          # confirme a conta, e que não é o root
chmod +x parte-2/scripts/*.sh parte-2/consultas/*.sh verificacao/*.sh
```

## Passo a passo — Parte 2, para o avaliador

A raw já está no repositório (`parte-1/dados/raw`), não é preciso baixar nada.

```bash
./parte-2/scripts/deploy.sh                  # bootstrap + init + workspace av2 + apply + carga (jobs trusted e refined)
./verificacao/verifica.sh                    # 13 critérios PASSA/FALHA (~10 min: roda o job trusted 3 vezes)
./parte-2/scripts/destroy.sh                 # stack, workspace, backend; devolve as configurações do Lake Formation
./verificacao/verifica.sh --pos-destroy      # prova que nada ficou
```

O que o `deploy.sh` faz antes do `apply`:
- **Guarda o estado da conta.** Grava em `parte-2/infra/` as configurações do Lake Formation e a lista dos grupos de log padrão do Glue que já existiam.
- **Gera o `backend.hcl`** a partir dos outputs do bootstrap.

O `destroy.sh` usa esses dois arquivos para devolver a conta como estava. Nenhum dos três arquivos vai para o Git.

### Explorar (opcional)

```bash
# ingestão: backfill de uma eleição e reprocessamento de uma partição
./parte-2/scripts/rodar-jobs.sh ANOS=2018
./parte-2/scripts/rodar-jobs.sh trusted ANOS=2022 FILTRO=nr_turno=2,cd_cargo=1

# custo: cada execução imprime bytes varridos, MB cobrados e US$, e grava em evidencias/parte-2/custos.csv
./parte-2/consultas/executar.sh parte-2/consultas/01_pergunta_votos_validos_por_regiao.sql   # refined, ~6 KB
./parte-2/consultas/executar.sh parte-2/consultas/05_pergunta_na_trusted.sql                 # mesma pergunta na trusted, ~1,3 MB
./parte-2/consultas/executar.sh parte-2/consultas/03_mesma_pergunta_na_raw.sql               # raw: morre no teto
./parte-2/consultas/executar.sh parte-2/consultas/03_mesma_pergunta_na_raw.sql --sem-teto    # raw: 185,55 MB
./parte-2/consultas/executar.sh parte-2/consultas/02_presidente_2t_por_regiao.sql            # recorte com poda de partição
./parte-2/consultas/executar.sh parte-2/consultas/06_recorte_sem_poda.sql                    # mesmo recorte sem a chave de partição

# Lake Formation: a mesma consulta como cada perfil
./parte-2/scripts/como.sh painel   "SELECT count(*) FROM eda262_g06_trusted.votos_validos_zona"   # RECUSADO
./parte-2/scripts/como.sh analista "SELECT count(*) FROM eda262_g06_trusted.votos_validos_zona"   # 407921
```

## Parte 1 (AV1)

Entregue na tag `av1-entrega`. Os scripts continuam executáveis e independentes da Parte 2 (backend com outra chave, workspace `av1`):

```bash
./parte-1/scripts/deploy.sh
./verificacao/verifica_parte-1.sh
./parte-1/scripts/destroy.sh
./verificacao/verifica_parte-1.sh --pos-destroy
```

A Parte 1 usa os nomes de bucket exatos do guia. Se o `apply` falhar com `BucketAlreadyExists`, rode `export TF_VAR_sufixo_conta_nos_buckets=true` antes do `deploy.sh`.

Para regerar os dados a partir dos ZIPs do TSE: `python3 parte-1/dados/preparar_dados.py`. A reconciliação do 2º turno precisa dizer **BATE** nos dois anos.

## Custos Esperados

- **Athena:** com Parquet, toda consulta legítima varre menos de 3 MB e paga o mínimo de 10 MB (US$ 0,0000477). A raw é cancelada pelo teto de 10 MiB, com o mesmo custo.
- **Glue:** cada execução do job trusted custa cerca de US$ 0,03 e a do refined cerca de US$ 0,02 (2 DPU, ~1–2 min, US$ 0,44 por DPU-hora). O `deploy.sh` faz uma carga e o `verifica.sh` roda o trusted mais 3 vezes: **~US$ 0,15 no total**. Nenhum job fica agendado.
- **S3, DynamoDB e CloudWatch Logs:** sob demanda, centavos por mês enquanto a stack estiver de pé.

Derrube tudo depois de avaliar (`destroy.sh` + `verifica.sh --pos-destroy`).

## Observações

- A partir do Terraform 1.11, o parâmetro `dynamodb_table` do backend S3 gera um aviso de depreciação (o recomendado passou a ser `use_lockfile`). O guia exige DynamoDB, então o aviso é esperado e não afeta o funcionamento.
- O `.terraform.lock.hcl` gerado no primeiro `init` é versionado, para fixar as versões do provider.
- **Bônus Kinesis Data Firehose:** não implementado nesta entrega.
