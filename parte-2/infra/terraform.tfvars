# Valores da Parte 2 do grupo g06. Este arquivo é versionado de propósito:
# o avaliador sobe a stack na conta dele com exatamente estas decisões.
# Cada valor abaixo foi medido e aprovado pelo grupo; o número que o sustenta
# está no DECISOES.md.

grupo  = "g06"
regiao = "us-east-1"

# Buckets com o ID da conta no fim (eda262-g06-lake-raw-<conta>). Os nomes
# exatos do guia continuam presos à conta da Parte 1 (CreateBucket devolve
# BucketAlreadyExists em qualquer outra conta), e nome de bucket é global.
# Com o sufixo, a stack sobe em qualquer conta. Bootstrap, deploy e destroy
# leem este mesmo valor.
sufixo_conta_nos_buckets = true

# DECISÃO DE PARTIÇÃO (DECISOES.md, Partição). Medido contra ano+cargo:
# 10 arquivos / 4.539.550 B contra 6 / 4.306.772 B (+5,4%), e a consulta 02
# varre 114.898 B contra 528.739 B (-78%): com o turno no caminho, cada arquivo
# guarda uma só eleição x turno x cargo, que é a unidade que o TSE publica.
chaves_particao_trusted = ["ano_eleicao", "nr_turno", "cd_cargo"]

# DECISÕES DE CUSTO (DECISOES.md, Custo), em bytes varridos. Tudo cai abaixo
# do mínimo cobrado pelo Athena (10 MB), então a meta é declarada em bytes, e
# cada uma falha se a decisão que ela protege for desfeita.
meta_bytes_pergunta = 65536    # 64 KiB: consulta 01 na refined varre 5.980 B; na trusted seriam 1.319.697 B
meta_bytes_recorte  = 262144   # 256 KiB: consulta 02 varre 114.898 B; com partição ano+cargo seriam 528.739 B
teto_bytes          = 10485760 # 10 MiB (o mínimo cobrado): a maior consulta legítima (04) varre ~2,6 MB; a raw (194,6 MB) morre

# Contrato da refined no catálogo (o que o consumidor lê antes do SQL).
contrato_refined = {
  descricao   = "Votos válidos para Presidente, Governador e Senador somados por região do Brasil (N, NE, CO, SE, S e exterior), turno, cargo e partido, nas eleições gerais de 2018 e 2022. Sem município, zona ou candidato a Governador/Senador."
  dono        = "Engenharia de Dados — grupo g06"
  atualizacao = "A cada nova carga da trusted (job eda262-g06-refined), reescrevendo só as eleições (ano_eleicao) recalculadas."
  comentarios = {
    nr_turno             = "Turno: 1 ou 2."
    cd_cargo             = "1 = Presidente, 3 = Governador, 5 = Senador."
    ds_cargo             = "PRESIDENTE | GOVERNADOR | SENADOR."
    regiao               = "N | NE | CO | SE | S | EX (exterior; só Presidente)."
    sg_partido           = "Sigla do partido (sempre preenchida nas cargas de 2018 e 2022)."
    candidato_presidente = "Nome de urna do candidato a Presidente; nulo para Governador e Senador (somados por partido)."
    votos_validos        = "Votos nominais válidos (sem brancos, nulos e anulados). Aditiva."
  }
}
