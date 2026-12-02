#!/usr/bin/env bash
# ----------------------------------------------------------------------------
# Sobe a Parte 2 do zero, em conta limpa:
#   1. guarda as configurações do Lake Formation da conta (o destroy as devolve)
#   2. bootstrap do backend (bucket de state + tabela de lock), state local
#   3. gera infra/backend.hcl a partir dos outputs do bootstrap
#   4. init da stack com backend remoto, seleciona/cria o workspace "av2"
#   5. apply da stack (módulo lake: camadas, catálogo, jobs, Lake Formation)
#   6. carga inicial: job trusted + job refined (scripts/rodar-jobs.sh)
# Uso (da raiz do repo):  ./parte-2/scripts/deploy.sh [--auto-approve] [--sem-carga]
# ----------------------------------------------------------------------------
set -euo pipefail
PARTE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export PARTE=parte-2
source "$PARTE_DIR/../verificacao/lib_athena.sh"   # define REGIAO a partir do terraform.tfvars
WORKSPACE="${WORKSPACE:-av2}"
AUTO=""; CARGA=1
for a in "$@"; do
  case "$a" in --auto-approve) AUTO="$a" ;; --sem-carga) CARGA=0 ;; *) echo "opção desconhecida: $a"; exit 2 ;; esac
done

for bin in terraform aws jq; do command -v "$bin" >/dev/null || { echo "falta $bin"; exit 1; }; done
QUEM=$(aws sts get-caller-identity --query Arn --output text)
echo "Conta: $(aws sts get-caller-identity --query Account --output text)  Região: $REGIAO  Identidade: $QUEM"
[[ "$QUEM" == *":root" ]] && { echo "Use um usuário ou papel IAM, não o root: o root não pode ser administrador do Lake Formation."; exit 1; }

ls "$PARTE_DIR"/../parte-1/dados/raw/tse/votacao_candidato_munzona/ano_*/*.csv* >/dev/null 2>&1 \
  || { echo "Sem a raw em parte-1/dados/raw. Rode antes: python3 parte-1/dados/preparar_dados.py"; exit 1; }

echo; echo "== 1/5 configurações do Lake Formation de antes da stack"
SNAP="$INFRA/lakeformation_antes.json"
if [[ -f "$SNAP" ]]; then
  echo "já guardadas em ${SNAP#$RAIZ/} (de um deploy anterior; não sobrescrevo)"
else
  aws lakeformation get-data-lake-settings --region "$REGIAO" --output json | jq '.DataLakeSettings' > "$SNAP"
  echo "guardadas em ${SNAP#$RAIZ/}: $(jq -c '{admins: [.DataLakeAdmins[].DataLakePrincipalIdentifier], db_default: [.CreateDatabaseDefaultPermissions[].Principal.DataLakePrincipalIdentifier]}' "$SNAP")"
fi
# O Glue cria sozinho o grupo de log padrão /aws-glue/jobs/logs-v2 (vazio, os
# nossos logs vão para /aws-glue/jobs/eda262-g06/*) e, em conta nova, também
# output/error. Anotamos quais já existiam: o destroy apaga só os que nós criamos.
LOGS_ANTES="$INFRA/glue_logs_antes.txt"
if [[ ! -f "$LOGS_ANTES" ]]; then
  for g in output error logs-v2; do
    aws logs describe-log-groups --region "$REGIAO" --log-group-name-prefix "/aws-glue/jobs/$g" \
      --query "logGroups[?logGroupName=='/aws-glue/jobs/$g'].logGroupName" --output text
  done | tr '\t' '\n' | grep -v '^$' > "$LOGS_ANTES" || true
  echo "grupos de log do Glue que já existiam: $(tr '\n' ' ' < "$LOGS_ANTES")"
fi

echo; echo "== 2/5 bootstrap do backend remoto"
terraform -chdir="$PARTE_DIR/bootstrap" init -input=false
terraform -chdir="$PARTE_DIR/bootstrap" apply -input=false -auto-approve -var "regiao=$REGIAO" -var "sufixo_conta_nos_buckets=$SUFIXO"
terraform -chdir="$PARTE_DIR/bootstrap" output -raw backend_hcl > "$INFRA/backend.hcl"
echo "backend.hcl gerado:"; sed 's/^/   /' "$INFRA/backend.hcl"

echo; echo "== 3/5 init com backend remoto + workspace '$WORKSPACE'"
terraform -chdir="$INFRA" init -input=false -reconfigure -backend-config=backend.hcl
terraform -chdir="$INFRA" workspace select "$WORKSPACE" 2>/dev/null \
  || terraform -chdir="$INFRA" workspace new "$WORKSPACE"

echo; echo "== 4/5 apply"
if [[ "$AUTO" == "--auto-approve" ]]; then
  terraform -chdir="$INFRA" apply -input=false -auto-approve
else
  terraform -chdir="$INFRA" apply -input=false
fi

if [[ $CARGA -eq 1 ]]; then
  echo; echo "== 5/5 carga inicial (todas as eleições): trusted e refined"
  "$PARTE_DIR/scripts/rodar-jobs.sh"
else
  echo; echo "== 5/5 carga pulada (--sem-carga). Rode: ./parte-2/scripts/rodar-jobs.sh"
fi

echo; echo "Pronto. Próximo passo: ./verificacao/verifica.sh"
