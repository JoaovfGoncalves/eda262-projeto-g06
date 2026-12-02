#!/usr/bin/env bash
# ----------------------------------------------------------------------------
# Derruba TUDO na ordem certa: primeiro a stack (que depende do backend),
# depois o workspace, depois o bootstrap do backend e, por último, devolve as
# configurações do Lake Formation que a conta tinha antes do deploy.
# Uso (da raiz do repo):  ./parte-2/scripts/destroy.sh [--auto-approve]
# Depois: ./verificacao/verifica.sh --pos-destroy
# ----------------------------------------------------------------------------
set -euo pipefail
PARTE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export PARTE=parte-2
source "$PARTE_DIR/../verificacao/lib_athena.sh"   # define REGIAO a partir do terraform.tfvars
WORKSPACE="${WORKSPACE:-av2}"
APROVA=(); [[ "${1:-}" == "--auto-approve" ]] && APROVA=(-auto-approve)

echo "== 1/4 destroy da stack (workspace '$WORKSPACE')"
terraform -chdir="$INFRA" workspace select "$WORKSPACE"
terraform -chdir="$INFRA" destroy -input=false ${APROVA[@]+"${APROVA[@]}"}

echo; echo "== 2/4 removendo o workspace (apaga o state vazio do bucket)"
terraform -chdir="$INFRA" workspace select default
terraform -chdir="$INFRA" workspace delete "$WORKSPACE" || true

echo; echo "== 3/4 destroy do bootstrap (bucket de state + tabela de lock)"
terraform -chdir="$PARTE_DIR/bootstrap" destroy -input=false -auto-approve -var "regiao=$REGIAO" -var "sufixo_conta_nos_buckets=$SUFIXO"
rm -f "$INFRA/backend.hcl"

# O destroy do aws_lakeformation_data_lake_settings zera as configurações da
# conta (administradores e o acesso padrão IAMAllowedPrincipals). Devolvemos as
# de antes do deploy, para a conta ficar como estava.
echo; echo "== 4/4 devolvendo as configurações do Lake Formation de antes do deploy"
SNAP="$INFRA/lakeformation_antes.json"
if [[ -f "$SNAP" ]]; then
  aws lakeformation put-data-lake-settings --region "$REGIAO" --data-lake-settings "file://$SNAP"
  echo "devolvidas: $(jq -c '{admins: [.DataLakeAdmins[].DataLakePrincipalIdentifier], db_default: [.CreateDatabaseDefaultPermissions[].Principal.DataLakePrincipalIdentifier]}' "$SNAP")"
  rm -f "$SNAP"
else
  echo "[!] sem ${SNAP#$RAIZ/}: nada a devolver (o deploy não foi feito por este repositório?)"
fi

# Grupos de log padrão que o próprio Glue criou ao rodar os nossos jobs (os
# nossos logs ficam em /aws-glue/jobs/eda262-g06/*, que o Terraform já apagou).
# Apagamos só os que não existiam antes do deploy E estão vazios.
echo; echo "== limpando os grupos de log padrão que o Glue criou durante a stack"
LOGS_ANTES="$INFRA/glue_logs_antes.txt"
if [[ -f "$LOGS_ANTES" ]]; then
  for g in /aws-glue/jobs/output /aws-glue/jobs/error /aws-glue/jobs/logs-v2; do
    grep -qx "$g" "$LOGS_ANTES" && { echo "$g já existia antes do deploy: fica"; continue; }
    existe=$(aws logs describe-log-groups --region "$REGIAO" --log-group-name-prefix "$g" \
      --query "logGroups[?logGroupName=='$g'].logGroupName" --output text)
    [[ -z "$existe" ]] && continue
    streams=$(aws logs describe-log-streams --region "$REGIAO" --log-group-name "$g" --max-items 1 \
      --query 'length(logStreams)' --output text 2>/dev/null | head -n 1)
    if [[ "$streams" == "0" ]]; then
      aws logs delete-log-group --region "$REGIAO" --log-group-name "$g" && echo "apagado $g (vazio, criado pelo Glue)"
    else
      echo "[!] $g foi criado durante a stack mas tem logs: não apago, confira"
    fi
  done
  rm -f "$LOGS_ANTES"
else
  echo "[!] sem ${LOGS_ANTES#$RAIZ/}: não sei quais grupos já existiam, não apago nada"
fi

echo; echo "Pronto. Prove: ./verificacao/verifica.sh --pos-destroy"
