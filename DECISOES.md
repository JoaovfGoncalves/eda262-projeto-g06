# DECISOES.md — grupo g06 · Partes 1 (AV1) e 2 (AV2)

**Cenário.** Resultados das eleições gerais brasileiras de 2018 e 2022, a partir dos dados abertos do TSE (*Votação nominal por município e zona*).

**Pergunta de negócio (descritiva).** Como os votos válidos para Presidente, Governador e Senador se distribuíram em cada região do Brasil (N, NE, CO, SE, S e exterior), no 1º e no 2º turno de 2018 e 2022?

**Como ler este arquivo.** Cada decisão diz o que escolhemos, o número medido que a sustenta e o que aceitamos perder. A Parte 1 é a linha de base: o que ela decidiu e continua valendo aparece como **Parte 1**; o que a Parte 2 mudou ou acrescentou aparece como **Parte 2**.

> Fontes dos números.
> **Parte 1:** `evidencias/perfil_dados.json`, `evidencias/custos.csv` e `evidencias/resultado_*.tsv` (Athena, 05/10/2026).
> **Parte 2:** `evidencias/parte-2/` (Athena e Glue, 02/12/2026): relatórios dos jobs (`relatorio_*.json`), `custos.csv`, `resultado_*.tsv`, fotografias dos arquivos antes e depois de cada backfill (`backfill_*.tsv`, `medicao_layout_*.tsv`) e as saídas do `verifica.sh`.

---

## 1. Grão

**Trusted (Partes 1 e 2, inalterado).** 1 linha de `votos_validos_zona` = votos válidos de **1 candidato**, em **1 zona eleitoral de 1 município**, em **1 turno**, para **1 cargo**, em **1 eleição (ano)**. A medida é `qt_votos_validos`, aditiva em todas as dimensões.

*Por que zona, e não região nem seção.* A pergunta é por região, mas guardar só o agregado por região impediria reconciliar com o TSE e recortar de outro jeito depois (UF, município). Seção eleitoral multiplicaria as linhas sem nenhuma pergunta que precise disso. Zona é o menor grão em que o TSE publica a votação nominal consolidada.

**Refined (Parte 2).** 1 linha de `votos_regiao` = votos válidos de **1 partido** (e, para Presidente, de **1 candidato**) em **1 região**, em **1 turno**, para **1 cargo**, em **1 eleição**. A medida é `votos_validos`, aditiva. Percentual e posição **não** são gravados: são calculados no SQL da consulta 01. Um percentual gravado deixaria de valer assim que alguém somasse linhas (duas regiões, os dois turnos), e o ranking depende do recorte de quem pergunta.

**Números.**
- Raw (cargos 1, 3 e 5): **414.721** linhas (223.833 em 2018 + 190.888 em 2022).
- Trusted: **407.921** linhas (222.227 + 185.694). As 6.800 de diferença são rejeições das regras de limpeza: 1.654 de eleições não gerais (decisão 10) e 5.146 de destinação não válida (decisão 8).
- A trusted da Parte 2 é produzida por um job Glue, não mais pelo script local, e reproduz a da Parte 1 **número a número**:

| | Parte 1 (`preparar_dados.py`) | Parte 2 (job `eda262-g06-trusted`) |
|---|---|---|
| Linhas 2018 / 2022 | 222.227 / 185.694 | 222.227 / 185.694 |
| Rejeitadas por eleição não geral 2018 / 2022 | 1.606 / 48 | 1.606 / 48 |
| Rejeitadas por destinação não válida (2022) | 5.146 | 5.146 |
| Votos excluídos (não geral 2018 / 2022; não válido 2022) | 1.431.699 / 262.849; 569.456 | 1.431.699 / 262.849; 569.456 |
| Linhas idênticas descartadas | 0 | 0 |
| Reconciliação do 2º turno com o TSE | diferença 0 nos 4 números | diferença 0 nos 4 números |

- Prova do grão no Athena, na trusted Parquet (`04_qualidade_grao.sql`): **407.921 linhas = 407.921 chaves distintas**, 0 repetidas, 0 com chave nula, 0 votos negativos.
- Refined: **620** linhas (333 em 2018 + 287 em 2022) = 620 chaves distintas. A soma de `votos_validos` por eleição é igual à da trusted: **538.178.703** em 2018 e **505.115.018** em 2022 (o job falha se não for).
- A consulta 01 na refined devolve as **149 linhas idênticas, byte a byte**, ao resultado da Parte 1 (`cmp`, critério [6] do `verifica.sh`).

**O que aceitamos perder.** Na trusted, o detalhe por seção e por urna. Na refined, município, zona e o nome dos candidatos a Governador e Senador: quem precisa disso consulta a trusted (perfil `analista`, decisão 7).

## 2. Chave

**Trusted (Partes 1 e 2).** `(ano_eleicao, nr_turno, cd_cargo, sg_uf, cd_municipio, nr_zona, sq_candidato)`, declarada no parâmetro `chave_primaria` da tabela no Glue.

*Por que `sq_candidato` e não `nr_candidato`.* O número de urna se repete: o 40 é candidato a governador em várias UFs, e o 13 existe em 2018 e em 2022. O sequencial do TSE identifica a candidatura. `sg_uf` é redundante com `cd_municipio`, mas separa o exterior (`ZZ`) de forma explícita.

*Duplicatas de origem.* O ZIP do TSE traz `_<UF>.csv` (cargos estaduais), `_BR.csv` (Presidente de todas as UFs e do exterior) e `_BRASIL.csv` (junção de tudo). Ler todos somaria cada voto duas vezes; ler só os arquivos por UF perderia o Presidente inteiro (foi o que aconteceu na primeira execução da Parte 1: a reconciliação errou por 57,7 milhões de votos em 2018). A cobertura é controlada por fatia (UF × cargo), na ordem UFs → BR → BRASIL:

| | 2018 | 2022 |
|---|---|---|
| Linhas dos arquivos por UF (Governador e Senador) | 130.233 | 109.209 |
| Linhas do Presidente vindas do `_BR.csv` | 93.600 | 81.679 |
| Linhas do `_BRASIL.csv` descartadas por duplicarem fatias já cobertas | 223.833 | 190.888 |

A conta fecha exatamente (130.233 + 93.600 = 223.833; 109.209 + 81.679 = 190.888). Essa seleção acontece uma vez, em `preparar_dados.py`, e a raw já pousa sem duplicata; o job da Parte 2 lê essa raw.

**Refined (Parte 2).** `(ano_eleicao, nr_turno, cd_cargo, regiao, sg_partido, candidato_presidente)`, declarada no parâmetro `chave_primaria`. `candidato_presidente` é nulo para Governador e Senador, que são somados por partido (decisão 9). Por isso a unicidade é medida sobre a tupla inteira, com o nulo tratado como valor: 620 linhas = 620 tuplas distintas.

**O que aceitamos perder.** Se duas linhas legítimas fossem idênticas em todas as colunas, contaríamos uma só (0 casos medidos). Aceitamos, porque a reconciliação com o resultado oficial bate voto a voto (decisão 8).

## 3. Partição

**Escolha (Parte 2).**
- Trusted: `ano_eleicao / nr_turno / cd_cargo`.
- Refined: `ano_eleicao`.
- Raw: continua sem partição, com uma tabela por eleição, porque o leiaute do TSE é um contrato **por eleição** e a raw é lida **por posição**. Os leiautes de 2018 e 2022 diferem nas posições 32–33 (`CD/DS_SITUACAO_DIPLOMA` × `CD/DS_SITUACAO_DCONST_DIPLOMA`). Uma tabela única leria uma eleição com os nomes da outra, sem erro.

**De que medição saiu a partição da trusted.** A Parte 1 apontava `ano_eleicao/cd_cargo` como candidata. Medimos as duas alternativas com os mesmos dados (407.921 linhas, mesmo job):

| Partição da trusted | Arquivos | Bytes Parquet | Menor arquivo | Consulta 02 (2º turno, Presidente) | Consulta 04 (tabela inteira) |
|---|---|---|---|---|---|
| `ano_eleicao/cd_cargo` | 6 | 4.306.772 | 563.933 | 528.739 B | 2.508.835 B |
| **`ano_eleicao/nr_turno/cd_cargo`** | **10** | **4.539.550** | **101.946** | **114.898 B** | **2.597.720 B** |

Com o turno no caminho, a consulta 02 lê **78% menos** (4,6×), ao custo de 5,4% a mais de bytes guardados e 4 arquivos a mais. Cada pasta passa a ser uma eleição × turno × cargo, que é a unidade em que o TSE publica e republica resultados, e também a unidade do reprocessamento pontual (decisão 6). Os resultados das consultas 02 e 04 são idênticos nos dois layouts.

**Achado da medição: as estatísticas do Parquet fazem uma segunda poda.** A consulta 06 refaz o recorte da 02 filtrando por colunas que **não** são partição (`ds_cargo = 'PRESIDENTE' AND dt_eleicao IN (...)`). Ela varreu **115.170 B**, quase o mesmo que a 02 com o filtro de partição (114.898 B). O motivo é que cada arquivo guarda uma só eleição × turno × cargo. As estatísticas min/max do rodapé do Parquet dizem ao Athena que o arquivo inteiro não bate com o filtro, e ele pula o arquivo sem ler os dados. No layout `ano_eleicao/cd_cargo`, os dois turnos ficavam no mesmo arquivo, nenhuma estatística separava um do outro, e a 02 varria 4,6× mais. A partição bem escolhida ajuda também quem não filtra pela chave.

**Refined por `ano_eleicao`.** A refined inteira tem **9.600 bytes** em 2 arquivos, então a partição não existe para economizar leitura. Ela existe porque a eleição é a unidade de recálculo: o job reescreve só as eleições que processou (decisão 6).

**Partições sem Crawler e sem `MSCK REPAIR`.** As duas tabelas usam *partition projection*: `ano_eleicao` inteiro de 2018 a 2030 de 4 em 4, `nr_turno` de 1 a 2, `cd_cargo` de 1 a 5 de 2 em 2, e `storage.location.template` montado a partir das chaves declaradas em `terraform.tfvars`. Uma eleição nova não exige registrar partição.

**O que aceitamos perder.** Arquivos pequenos (100 KB–860 KB), muito abaixo do tamanho que o Parquet aproveita bem. Com este volume (4,5 MB), qualquer layout teria arquivos pequenos. Com 2026 a trusted terá 15 arquivos, ainda sem custo de listagem relevante. Na refined, a partição vale pela idempotência, não pelo custo.

## 4. Formato

**Escolha.**
- **Raw (Partes 1 e 2):** as linhas originais do CSV do TSE, byte a byte (ISO-8859-1, `;`, campos entre aspas), em texto puro, lidas com `OpenCSVSerde` com as 50 colunas como `string`. A raw nunca quebra na leitura e não interpreta nada.
- **Trusted e refined (Parte 2):** **Parquet com compressão Snappy**, tipos gravados no próprio arquivo (`int`, `bigint`, `date`, `string`), lidos com `ParquetHiveSerDe`.

**De que medição saiu.**

| Camada | Formato | Bytes |
|---|---|---|
| raw | CSV texto puro | 194.561.331 |
| trusted, Parte 1 | TSV texto puro | 39.389.814 |
| trusted, Parte 1, se fosse gzip | TSV gzip | 2.907.940 |
| **trusted, Parte 2** | **Parquet + Snappy** | **4.539.550** (8,7× menor que o TSV) |
| **refined, Parte 2** | **Parquet + Snappy** | **9.600** |

Em bytes guardados, o TSV com gzip seria menor que o Parquet. Mas o gzip obriga o Athena a ler e descomprimir tudo, e o Parquet não: a mesma pergunta varre **1.319.697 B** na trusted Parquet (consulta 05) contra 39.389.814 B no TSV da Parte 1 (**−96,6%**). O Athena lê só as 5 colunas de dados que a pergunta usa, das 12 gravadas no arquivo (as 3 chaves de partição vêm do caminho), e pula arquivos pelas estatísticas (decisão 3). Por isso a Parte 1 gravou texto puro: era a linha de base honesta para este ganho aparecer.

**O que aceitamos perder.** O Parquet não se lê no editor de texto: conferir um valor exige o Athena ou o Spark. A raw continua em texto, com os acentos quebrados no Athena (ISO-8859-1), como sujeira documentada que a trusted corrige.

## 5. Custo

**Escolha (Parte 2).** Workgroup `eda262-g06-wg` com configuração imposta e teto `bytes_scanned_cutoff_per_query` = **10.485.760 bytes (10 MiB)**, mais duas **metas por consulta, declaradas em bytes varridos** em `terraform.tfvars` e cobradas pelo `verifica.sh`:

| Variável | Valor | Medido | Falha se… |
|---|---|---|---|
| `meta_bytes_pergunta` (consulta 01, refined) | 65.536 B (64 KiB) | 5.980–6.028 B | a pergunta voltar para a trusted (1.319.697 B) |
| `meta_bytes_recorte` (consulta 02, trusted) | 262.144 B (256 KiB) | 114.898 B | a partição voltar para `ano_eleicao/cd_cargo` (528.739 B) |
| `teto_bytes` (workgroup) | 10.485.760 B (10 MiB) | maior consulta legítima: 04, 2.597.720 B | — a raw (194.561.331 B) morre nele |

**Por que a meta é em bytes e não em US$.** O Athena cobra no mínimo 10 MB por consulta. Com Parquet, **toda** consulta legítima fica abaixo disso e custa os mesmos US$ 0,00004768. Uma meta em dólar nunca falharia e não protegeria nada. Em bytes, cada meta é o número medido com folga e quebra se a decisão que ela protege for desfeita.

**Por que o teto caiu de 111 MiB para 10 MiB.** Na Parte 1 o piso do intervalo útil era a trusted em TSV (39,4 MB). Na Parte 2 a maior consulta legítima varre 2,6 MB, e 10 MiB é o menor teto que o Terraform aceita (a validação exige ≥ 10 MiB, o mínimo cobrado). A varredura larga da raw continua morrendo, e agora é cancelada aos 10 MB, cobrada US$ 0,00004768, em vez de 111 MB e US$ 0,00052929 na Parte 1.

**A mesma pergunta em cada camada.** Na trusted TSV da Parte 1, na trusted Parquet e na refined, o resultado é idêntico (`cmp`, 149 linhas). Na raw, a consulta 03 não reproduz a resposta: é o recorte da consulta 02, aproximado de propósito. O que ela mede é a varredura, porque o CSV sem partição obriga qualquer consulta a ler as duas tabelas inteiras.

| Onde a pergunta é lida | Consulta | Bytes varridos | MB cobrados | US$ |
|---|---|---|---|---|
| raw CSV, sem teto (workgroup `primary`) | 03 `--sem-teto` | 194.561.331 | 186 | 0,00088692 |
| raw CSV, no workgroup do grupo | 03 | CANCELADA no teto | 10 | 0,00004768 |
| trusted TSV (Parte 1) | 01 da Parte 1 | 39.389.814 | 38 | 0,00018120 |
| trusted Parquet | 05 | 1.319.697 | 10 (mínimo) | 0,00004768 |
| **refined Parquet** | **01** | **6.028** | **10 (mínimo)** | **0,00004768** |

Na refined, a pergunta lê **32.276× menos bytes** do que a varredura da raw (194.561.331 ÷ 6.028). Em dólar, a queda fica escondida pelo mínimo de 10 MB: US$ 0,00018120 → US$ 0,00004768 (3,8×) em relação à Parte 1.

**Recorte do 2º turno (consulta 02), Parte 1 → Parte 2:** 39.389.814 B → **114.898 B** (343× menos).

**Custo da ingestão (Glue 4.0, 2 workers G.1X = 2 DPU, US$ 0,44 por DPU-hora, cobrado por segundo).** O job trusted levou de 87 s a 157 s (média 118 s, 9 execuções), cerca de **US$ 0,03** por execução. O refined levou de 56 s a 96 s (média 69 s), cerca de **US$ 0,02**. Uma carga completa custa ~US$ 0,05, e o `verifica.sh` roda o trusted 3 vezes (~US$ 0,09). `timeout = 15` min é o freio de custo se um job travar. Nenhum job fica agendado.

**O que aceitamos perder.**
- No workgroup do grupo, consulta ad hoc na raw fica bloqueada, como na Parte 1. A medição da raw usa o workgroup `primary`, que não pertence à stack.
- Com teto de 10 MiB, um `SELECT *` que materialize a trusted inteira ainda passa (4,5 MB), mas uma trusted dez vezes maior não passaria. Quando o volume crescer, o teto sobe junto, com nova medição.

### Linha de base da Parte 1 (como entregue)

| Consulta | Workgroup | Estado | Bytes varridos | MB cobrados | US$ |
|---|---|---|---|---|---|
| 01 pergunta (trusted TSV) | eda262-g06-wg | SUCCEEDED | 39.389.814 | 38 | 0,00018120 |
| 02 Presidente 2º turno, versão inicial com JOIN | eda262-g06-wg | SUCCEEDED | 78.779.628 | 76 | 0,00036240 |
| 02 Presidente 2º turno, corrigida | eda262-g06-wg | SUCCEEDED | 39.389.814 | 38 | 0,00018120 |
| 03 raw, sem teto | primary | SUCCEEDED | 194.561.331 | 186 | 0,00088692 |
| 03 raw | eda262-g06-wg | CANCELLED (teto 111 MiB) | 116.391.936 | 111 | 0,00052929 |
| 04 prova do grão | eda262-g06-wg | SUCCEEDED | 39.389.814 | 38 | 0,00018120 |

Na Parte 1 a primeira versão da consulta 02 lia a trusted duas vezes (`JOIN` de uma CTE com ela mesma, que o Athena não materializa), e foi reescrita com agregação condicional. A consulta 02 da Parte 2 mantém essa forma.

---

## 6. Ingestão idempotente e backfill (Parte 2)

**Escolha.** Dois jobs Glue PySpark, versionados em `parte-2/jobs/` e criados pelo Terraform:
- `eda262-g06-trusted`: raw → trusted. Lê os CSV pela posição, com o contrato `schemas/*.json`, e aplica as regras da Parte 1 na mesma ordem.
- `eda262-g06-refined`: trusted → refined.

Os dois gravam com `partitionOverwriteMode=dynamic`: cada execução **substitui só as pastas de partição que escreve**, e nada se acumula. Dois argumentos escolhem o recorte:
- `--ANOS todos | 2018 | 2022`;
- `--FILTRO col=valor[,col=valor]`, só sobre chaves de partição. O job recusa filtro em outra coluna, porque reescreveria uma pasta com parte do conteúdo.

O refined recusa `--FILTRO` e recalcula sempre a eleição inteira, porque a pasta dele é a eleição.

**Prova de idempotência** (`verifica.sh` [9]). Reexecutar a carga completa mantém **407.921 linhas, 1.043.293.721 votos e 10 arquivos Parquet**, antes e depois.

**Cenário A, backfill histórico.**
1. Carga só de 2022: 185.694 linhas, 3 pastas, reconciliação 2022 bate.
2. Backfill de 2018 (`ANOS=2018`): o job gravou 222.227 linhas nas pastas de 2018. Os arquivos de 2022, na trusted e na refined, ficaram com o **mesmo `LastModified`** (`evidencias/parte-2/backfill_A_*_antes.tsv` × `_depois.tsv`). A tabela fechou em 407.921 linhas, igual à Parte 1.

**Cenário B, reprocessamento pontual.** Simula a republicação de um resultado pelo TSE: `ANOS=2022 FILTRO=nr_turno=2,cd_cargo=1` (2022 · 2º turno · Presidente, a partição da consulta 02 e da reconciliação). O job regravou **1 pasta (12.566 linhas)**, e as outras 9 ficaram intocadas (`backfill_B_trusted_*.tsv`). Linhas, soma de votos e reconciliação não mudaram.

O critério [10] do `verifica.sh` refaz os dois cenários a cada execução. Em cada um, compara `LastModified` arquivo a arquivo e exige que só o alvo mude.

**Relatório de cada execução.** Cada job grava um JSON em `s3://eda262-g06-glue-jobs-…/relatorios/`, e `rodar-jobs.sh` copia o JSON para `evidencias/parte-2/`. O relatório traz contagens por regra, pastas gravadas, arquivos e bytes, e a reconciliação. A conferência roda depois da gravação, sobre a tabela inteira. Se a reconciliação, a unicidade da chave ou, no refined, a soma por eleição contra a trusted falharem, **o job termina em FAILED**, o `rodar-jobs.sh` para antes do job seguinte e o `verifica.sh` acusa.

**O que aceitamos perder.**
- O overwrite dinâmico não é atômico por pasta: durante os ~2 min do job, quem consultar a partição sendo reescrita pode vê-la vazia. Aceitável numa carga eventual (eleição a cada 2 anos), sem consumidor em tempo real.
- O Glue deixa objetos vazios `*_$folder$` ao lado das pastas. O Athena os ignora (estão fora dos caminhos da projeção), e o `force_destroy` os remove.

## 7. Permissão por camada: Lake Formation (Parte 2)

**Escolha.** Um database por camada (`eda262_g06_raw`, `_trusted`, `_refined`), os três buckets de camada registrados no Lake Formation com papel próprio (`eda262-g06-lakeformation`), e dois perfis de consumo assumíveis:

| Perfil | Quem é | raw | trusted | refined |
|---|---|---|---|---|
| `eda262-g06-painel` | redação/jornalismo: publica o resultado por região | **recusado** | **recusado** | lê |
| `eda262-g06-analista` | analista de dados: recorta por UF, município, candidato | **recusado** | lê | lê |
| administrador do Lake Formation (quem faz o deploy) e o papel dos jobs | engenharia | lê | lê/grava | lê/grava |

As permissões são `DESCRIBE` no database e `SELECT`/`DESCRIBE` na **tabela nomeada**, não no database inteiro. Uma tabela nova na refined fica invisível ao `painel` até alguém concedê-la, e esse custo de operação foi escolhido de propósito: publicar para a redação é uma decisão explícita.

**Prova** (`verifica.sh` [11], assumindo cada papel). O `painel` lê a refined (1.043.293.721 votos) e é recusado na trusted, na raw e na leitura direta do S3. O `analista` lê a trusted (407.921 linhas) e a refined, e é recusado na raw e no S3. A recusa vem do próprio Lake Formation, por exemplo: `Insufficient Lake Formation permission(s): Required Describe on eda262_g06_trusted`.

**Sem apagar a configuração de quem avalia.**
- O `aws_lakeformation_data_lake_settings` define os administradores como a **união** dos que a conta já tinha com quem faz o deploy.
- O `deploy.sh` guarda as configurações da conta antes da stack, e o `destroy.sh` as devolve. O destroy desse recurso zeraria os administradores e o acesso padrão `IAMAllowedPrincipals` da conta.
- O deploy recusa credencial root, que não pode ser administradora do Lake Formation.

**O que aceitamos perder.** Os jobs leem e gravam direto no S3, fora do catálogo, então o Lake Formation não os controla. O limite deles é o IAM: o job lê só a raw e grava só trusted, refined e o próprio bucket. Não há filtro de linha ou de coluna. O `analista` vê todas as colunas da trusted, o que é aceitável porque são dados públicos do TSE.

---

## Decisões complementares

**8. O que é "voto válido".** São os votos nominais dados a candidatos, sem brancos, nulos e votos anulados (candidatura indeferida ou *sub judice*). Entram só as linhas cuja `NM_TIPO_DESTINACAO_VOTOS` começa com "Válido", com a quantidade de `QT_VOTOS_NOMINAIS_VALIDOS`. Votos excluídos por destinação não válida: **0** em 2018 e **569.456** em 2022. Prova: o 2º turno para Presidente bate voto a voto com o resultado oficial do TSE, com diferença zero, na trusted da Parte 1, no relatório do job da Parte 2 e no Athena (critério [5]):

| Eleição | Candidato | Trusted | Oficial TSE |
|---|---|---|---|
| 2018 | nº 17 | 57.797.847 | 57.797.847 |
| 2018 | nº 13 | 47.040.906 | 47.040.906 |
| 2022 | nº 13 | 60.345.999 | 60.345.999 |
| 2022 | nº 22 | 58.206.354 | 58.206.354 |

**9. Governador e Senador por partido.** Cada UF tem os próprios candidatos, então somar "candidatos" de estados diferentes numa região não faz sentido. Na refined, esses cargos são somados por partido e `candidato_presidente` fica nulo. No Senado de 2018 havia duas vagas por UF e cada eleitor votou duas vezes, então os percentuais são de votos, não de eleitores. A região `EX` (exterior) só existe para Presidente.

**10. Eleições não gerais ficam fora da trusted.** O arquivo anual do TSE mistura com a eleição geral as suplementares do mesmo ano. Linhas com data diferente das quatro datas das eleições gerais ficam na raw e saem da trusted: 1.606 linhas (1.431.699 votos) em 2018, compatível com a suplementar para governador do Tocantins em junho de 2018, e 48 linhas (262.849 votos) em 2022.

**11. Schema sem Crawler.** Trusted e refined têm cada coluna declarada à mão no HCL, com tipo e comentário. A refined também tem descrição, dono, frequência de atualização, grão e chave no catálogo, que é o contrato que o consumidor lê antes do SQL (critério [3]). A raw tem as 50 colunas em `schemas/raw_votacao_candidato_munzona_<ano>.json`, o mesmo arquivo que o Terraform usa para declarar a tabela e o job usa para ler o CSV pela posição. Uma eleição nova só entra em `--ANOS todos` quando o contrato dela existir.

**12. Módulo, backend e workspace.** A raiz só compõe: grupo, região, partição, metas, teto, contrato e consultas publicadas. Tudo o que vira recurso fica no módulo `lake`. O backend (bucket de state versionado + tabela DynamoDB de lock) vive em `parte-2/bootstrap/`, com state local, com a chave `parte-2/terraform.tfstate`. É o primeiro a subir e o último a cair. O workspace `av2` isola o state desta entrega.

**13. Nome dos buckets: padrão do guia + ID da conta.** Na Parte 1 os buckets tinham o nome exato do guia (`eda262-g06-lake-raw`). A conta AWS da Parte 1 deixou de aceitar as credenciais do grupo, e a Parte 2 foi feita em outra conta. Os nomes que a conta da Parte 1 usou continuam indisponíveis: em qualquer outra conta, `CreateBucket` devolve `BucketAlreadyExists` para `eda262-g06-tfstate`, `-lake-raw`, `-lake-trusted` e `-athena-resultados` (medido; nomes novos como `-lake-refined` estão livres). Nome de bucket é global, então a Parte 2 liga `sufixo_conta_nos_buckets = true` em `terraform.tfvars`: os buckets se chamam `eda262-g06-lake-raw-<conta>` e similares, nas duas stacks. O bootstrap, o deploy e o destroy leem o mesmo valor. **O que aceitamos perder:** o nome deixa de ser exatamente o previsto no guia. O prefixo `eda262-g06-` e as três tags continuam em todo recurso (critério [2]), e a stack passa a subir em qualquer conta sem colisão.

**14. Logs dos jobs sem órfãos.** Sem configuração, o Glue cria por conta própria `/aws-glue/jobs/output`, `/error` e `/logs-v2`: grupos da conta, sem prefixo nem tags, que sobrariam depois do destroy. Os jobs gravam em grupos nossos, criados e destruídos pelo Terraform (`/aws-glue/jobs/eda262-g06/{output,error,logs-v2}`, retenção de 7 dias, com tags), via `--custom-logGroup-prefix` e `--continuous-log-logGroup`. Mesmo assim, o Glue cria o grupo padrão `/aws-glue/jobs/logs-v2` **vazio** ao iniciar um job. O `deploy.sh` anota quais grupos padrão já existiam, e o `destroy.sh` apaga só os que a stack fez surgir e estão vazios. O `verifica.sh --pos-destroy` confere que nenhum grupo `eda262-g06` ficou (P9) e que nenhum recurso com as tags do grupo sobrou (P8).
