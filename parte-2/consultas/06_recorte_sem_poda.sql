-- ============================================================================
-- COMPARAÇÃO DE PODA: o recorte da consulta 02, filtrado por colunas que NÃO
-- são chave de partição (ds_cargo e dt_eleicao no lugar de cd_cargo e nr_turno).
-- O resultado é idêntico ao da 02 (cmp). Sem poda de partição o Athena lista
-- todas as pastas, mas varre quase o mesmo: cada arquivo Parquet guarda uma só
-- eleição x turno x cargo, e as estatísticas min/max do rodapé deixam pular os
-- arquivos que não batem com o filtro sem ler os dados. Com a partição antiga
-- (ano+cargo), os dois turnos ficavam no mesmo arquivo e a 02 varria 4,6x mais.
-- ============================================================================
WITH por_regiao AS (
    SELECT ano_eleicao, regiao, nm_urna_candidato, sg_partido,
           SUM(qt_votos_validos) AS votos_validos
    FROM eda262_g06_trusted.votos_validos_zona
    WHERE ds_cargo = 'PRESIDENTE' AND dt_eleicao IN (DATE '2018-10-28', DATE '2022-10-30')
    GROUP BY 1, 2, 3, 4
),
ranqueado AS (
    SELECT *,
           100 * CAST(votos_validos AS double) / SUM(votos_validos) OVER (PARTITION BY ano_eleicao, regiao) AS pct,
           ROW_NUMBER() OVER (PARTITION BY ano_eleicao, regiao ORDER BY votos_validos DESC) AS pos
    FROM por_regiao
)
SELECT
    ano_eleicao,
    regiao,
    MAX(CASE WHEN pos = 1 THEN nm_urna_candidato || ' (' || sg_partido || ')' END) AS a_frente,
    ROUND(MAX(CASE WHEN pos = 1 THEN pct END), 2)                                  AS pct_a_frente,
    MAX(CASE WHEN pos = 2 THEN nm_urna_candidato || ' (' || sg_partido || ')' END) AS segundo,
    ROUND(MAX(CASE WHEN pos = 2 THEN pct END), 2)                                  AS pct_segundo,
    ROUND(MAX(CASE WHEN pos = 1 THEN pct END) - MAX(CASE WHEN pos = 2 THEN pct END), 2) AS margem_pp,
    SUM(CASE WHEN pos IN (1, 2) THEN votos_validos END)                            AS votos_validos_regiao
FROM ranqueado
GROUP BY ano_eleicao, regiao
ORDER BY ano_eleicao,
         CASE regiao WHEN 'N' THEN 1 WHEN 'NE' THEN 2 WHEN 'CO' THEN 3
                     WHEN 'SE' THEN 4 WHEN 'S' THEN 5 ELSE 6 END
