-- ============================================================================
-- PERGUNTA DE NEGÓCIO (descritiva)
-- Como os votos válidos para Presidente, Governador e Senador se distribuíram
-- em cada região do Brasil (N, NE, CO, SE, S e exterior), no 1º e no 2º turno
-- das eleições gerais de 2018 e 2022?
--
-- Parte 2: lida na REFINED (votos já somados por região), não mais na trusted.
-- Presidente: por candidato (a disputa é a mesma no país inteiro).
-- Governador e Senador: por PARTIDO, porque cada UF tem candidatos próprios e
-- somar "candidatos" de estados diferentes numa região não faz sentido.
-- Percentual sobre os votos válidos da região, do cargo e do turno.
-- Mostra os 3 primeiros de cada recorte. Mesma expressão da Parte 1: o
-- resultado tem de ser idêntico ao de evidencias/resultado_01_*.tsv.
-- ============================================================================
WITH por_regiao AS (
    SELECT
        ano_eleicao,
        nr_turno,
        cd_cargo,
        ds_cargo,
        regiao,
        COALESCE(sg_partido, '(sem sigla)')                    AS sg_partido,
        candidato_presidente,
        SUM(votos_validos)                                     AS votos_validos
    FROM eda262_g06_refined.votos_regiao
    GROUP BY 1, 2, 3, 4, 5, 6, 7
),
com_percentual AS (
    SELECT
        *,
        ROUND(100 * CAST(votos_validos AS double)
              / SUM(votos_validos) OVER (PARTITION BY ano_eleicao, nr_turno, cd_cargo, regiao), 2)
                                                               AS pct_votos_validos,
        RANK() OVER (PARTITION BY ano_eleicao, nr_turno, cd_cargo, regiao
                     ORDER BY votos_validos DESC)              AS posicao
    FROM por_regiao
)
SELECT
    ano_eleicao,
    nr_turno,
    ds_cargo,
    regiao,
    posicao,
    sg_partido,
    candidato_presidente,
    votos_validos,
    pct_votos_validos
FROM com_percentual
WHERE posicao <= 3
ORDER BY
    ano_eleicao,
    nr_turno,
    cd_cargo,
    CASE regiao WHEN 'N' THEN 1 WHEN 'NE' THEN 2 WHEN 'CO' THEN 3
                WHEN 'SE' THEN 4 WHEN 'S' THEN 5 ELSE 6 END,
    posicao
