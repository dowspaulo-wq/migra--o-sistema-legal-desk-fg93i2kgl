-- Unificação de categorias de despesa (decisão do Douglas):
-- 1. "Impostos" / "Impostos e Tributos" / variações com "imposto" passam a ser "Tributos"
-- 2. Qualquer variação de "repasse ao cliente" passa a ser "Repasse ao cliente"
--    (grafia usada nas transações existentes)
-- Nenhum lançamento é apagado: só reclassificação de categoria.
-- Idempotente: rodar de novo não muda nada.

-- 1) Transactions: impostos -> Tributos
UPDATE public.transactions
SET category = 'Tributos'
WHERE category IS NOT NULL
  AND lower(trim(category)) <> 'tributos'
  AND (lower(trim(category)) LIKE '%imposto%' OR lower(trim(category)) LIKE '%tribut%')
  AND NOT lower(trim(category)) LIKE '%repasse%';

-- 2) Transactions: variações de repasse -> "Repasse ao cliente"
UPDATE public.transactions
SET category = 'Repasse ao cliente'
WHERE category IS NOT NULL
  AND lower(trim(category)) <> 'repasse ao cliente'
  AND lower(trim(category)) LIKE '%repasse%';

-- 3) settings."transactionCategories": remove grafias duplicadas e variações,
--    garantindo "Repasse ao cliente" e "Tributos" presentes exatamente uma vez.
UPDATE public.settings
SET "transactionCategories" = (
  SELECT jsonb_agg(cat ORDER BY cat)
  FROM (
    WITH cleaned AS (
      SELECT
        jsonb_array_elements_text("transactionCategories") AS raw
    ),
    canonical AS (
      SELECT
        CASE
          WHEN lower(trim(raw)) LIKE '%repasse%' THEN 'Repasse ao cliente'
          WHEN lower(trim(raw)) LIKE '%imposto%' OR lower(trim(raw)) LIKE '%tribut%' THEN 'Tributos'
          ELSE raw
        END AS cat
      FROM cleaned
    )
    SELECT DISTINCT cat FROM canonical
  ) u
  WHERE cat IS NOT NULL AND trim(cat) <> ''
)
WHERE "transactionCategories" IS NOT NULL
  AND jsonb_typeof("transactionCategories") = 'array'
  AND EXISTS (
    SELECT 1
    FROM jsonb_array_elements_text("transactionCategories") el
    WHERE lower(trim(el)) LIKE '%imposto%'
       OR (lower(trim(el)) LIKE '%tribut%' AND lower(trim(el)) <> 'tributos')
       OR (lower(trim(el)) LIKE '%repasse%' AND lower(trim(el)) <> 'repasse ao cliente')
  );
