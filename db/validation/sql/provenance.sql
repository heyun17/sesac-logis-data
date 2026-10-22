-- Data Freeze v1
-- Domain: provenance
-- STATUS: IMPLEMENTED
-- Cost: MEDIUM/HIGH (one aggregate scan of each canonical fact)
-- PROV-003..006 independent raw/recovery/enrichment replay is implemented in provenance_deep.sql.

WITH catalog_sales_summary AS (
    SELECT
        SUM(CASE
                WHEN cs_sold_date_source NOT IN ('ORIGINAL','EXACT_RECOVERY','DETERMINISTIC_ENRICHMENT') OR cs_sold_date_source IS NULL
                  OR cs_ship_date_source NOT IN ('ORIGINAL','EXACT_RECOVERY','DETERMINISTIC_ENRICHMENT') OR cs_ship_date_source IS NULL
                  OR cs_warehouse_source NOT IN ('ORIGINAL','EXACT_RECOVERY','DETERMINISTIC_ENRICHMENT') OR cs_warehouse_source IS NULL
                  OR cs_quantity_source NOT IN ('ORIGINAL','EXACT_RECOVERY','DETERMINISTIC_ENRICHMENT') OR cs_quantity_source IS NULL
                THEN 1 ELSE 0
            END)::HUGEINT AS undefined_or_missing,
        SUM(CASE WHEN cs_quantity_source = 'EXACT_RECOVERY' THEN 1 ELSE 0 END)::HUGEINT AS qty_exact,
        SUM(CASE WHEN cs_quantity_source = 'DETERMINISTIC_ENRICHMENT' THEN 1 ELSE 0 END)::HUGEINT AS qty_enriched
    FROM canonical_catalog_sales
),
web_sales_summary AS (
    SELECT
        SUM(CASE
                WHEN ws_sold_date_source NOT IN ('ORIGINAL','EXACT_RECOVERY','DETERMINISTIC_ENRICHMENT') OR ws_sold_date_source IS NULL
                  OR ws_ship_date_source NOT IN ('ORIGINAL','EXACT_RECOVERY','DETERMINISTIC_ENRICHMENT') OR ws_ship_date_source IS NULL
                  OR ws_warehouse_source NOT IN ('ORIGINAL','EXACT_RECOVERY','DETERMINISTIC_ENRICHMENT') OR ws_warehouse_source IS NULL
                  OR ws_quantity_source NOT IN ('ORIGINAL','EXACT_RECOVERY','DETERMINISTIC_ENRICHMENT') OR ws_quantity_source IS NULL
                THEN 1 ELSE 0
            END)::HUGEINT AS undefined_or_missing,
        SUM(CASE WHEN ws_quantity_source = 'EXACT_RECOVERY' THEN 1 ELSE 0 END)::HUGEINT AS qty_exact,
        SUM(CASE WHEN ws_quantity_source = 'DETERMINISTIC_ENRICHMENT' THEN 1 ELSE 0 END)::HUGEINT AS qty_enriched
    FROM canonical_web_sales
),
catalog_returns_summary AS (
    SELECT
        SUM(CASE
                WHEN cr_return_quantity_source NOT IN ('ORIGINAL','EXACT_RECOVERY','DETERMINISTIC_ENRICHMENT','BUSINESS_POLICY','BUSINESS_POLICY_OUTBOUND_WAREHOUSE_FALLBACK') OR cr_return_quantity_source IS NULL
                  OR cr_warehouse_source NOT IN ('ORIGINAL','EXACT_RECOVERY','DETERMINISTIC_ENRICHMENT','BUSINESS_POLICY','BUSINESS_POLICY_OUTBOUND_WAREHOUSE_FALLBACK') OR cr_warehouse_source IS NULL
                  OR cr_return_date_source NOT IN ('ORIGINAL','EXACT_RECOVERY','DETERMINISTIC_ENRICHMENT','BUSINESS_POLICY','BUSINESS_POLICY_OUTBOUND_WAREHOUSE_FALLBACK') OR cr_return_date_source IS NULL
                THEN 1 ELSE 0
            END)::HUGEINT AS undefined_or_missing,
        SUM(CASE WHEN cr_warehouse_source = 'BUSINESS_POLICY_OUTBOUND_WAREHOUSE_FALLBACK' THEN 1 ELSE 0 END)::HUGEINT AS warehouse_fallback_count
    FROM canonical_catalog_returns
),
web_returns_summary AS (
    SELECT
        SUM(CASE
                WHEN wr_return_quantity_source NOT IN ('ORIGINAL','EXACT_RECOVERY','DETERMINISTIC_ENRICHMENT','BUSINESS_POLICY','BUSINESS_POLICY_OUTBOUND_WAREHOUSE_FALLBACK') OR wr_return_quantity_source IS NULL
                  OR wr_return_warehouse_source NOT IN ('ORIGINAL','EXACT_RECOVERY','DETERMINISTIC_ENRICHMENT','BUSINESS_POLICY','BUSINESS_POLICY_OUTBOUND_WAREHOUSE_FALLBACK') OR wr_return_warehouse_source IS NULL
                  OR wr_return_date_source NOT IN ('ORIGINAL','EXACT_RECOVERY','DETERMINISTIC_ENRICHMENT','BUSINESS_POLICY','BUSINESS_POLICY_OUTBOUND_WAREHOUSE_FALLBACK') OR wr_return_date_source IS NULL
                THEN 1 ELSE 0
            END)::HUGEINT AS undefined_or_missing
    FROM canonical_web_returns
),
combined AS (
    SELECT
        (cs.undefined_or_missing + ws.undefined_or_missing + cr.undefined_or_missing + wr.undefined_or_missing)::HUGEINT AS undefined_labels,
        (cs.undefined_or_missing + ws.undefined_or_missing + cr.undefined_or_missing + wr.undefined_or_missing)::HUGEINT AS missing_critical_provenance,
        cs.qty_exact AS catalog_qty_exact,
        cs.qty_enriched AS catalog_qty_enriched,
        ws.qty_exact AS web_qty_exact,
        ws.qty_enriched AS web_qty_enriched,
        cr.warehouse_fallback_count
    FROM catalog_sales_summary cs
    CROSS JOIN web_sales_summary ws
    CROSS JOIN catalog_returns_summary cr
    CROSS JOIN web_returns_summary wr
)
SELECT 'PROV-001' AS check_id, undefined_labels AS actual_value, 'canonical source label outside frozen provenance vocabulary or NULL' AS detail FROM combined
UNION ALL SELECT 'PROV-002', missing_critical_provenance, 'critical canonical field missing/undefined source provenance' FROM combined
UNION ALL SELECT 'PROV-007', catalog_qty_exact, 'Catalog quantity EXACT_RECOVERY count' FROM combined
UNION ALL SELECT 'PROV-008', catalog_qty_enriched, 'Catalog quantity DETERMINISTIC_ENRICHMENT count' FROM combined
UNION ALL SELECT 'PROV-009', web_qty_exact, 'Web quantity EXACT_RECOVERY count' FROM combined
UNION ALL SELECT 'PROV-010', web_qty_enriched, 'Web quantity DETERMINISTIC_ENRICHMENT count' FROM combined
UNION ALL SELECT 'PROV-011', warehouse_fallback_count, 'Catalog return warehouse BUSINESS_POLICY fallback count' FROM combined;
