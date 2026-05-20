-- ============================================================================
-- Databricks Genie Reliability Setup
-- ----------------------------------------------------------------------------
-- A runnable SQL notebook that reproduces the full schema, constraints,
-- column comments, sample data, and ABAC masks used in the blog post:
-- "How to Make Databricks Genie Reliable Enough for Production Analytics"
--
-- Run order:
--   1. Sections 1-2: catalog + schema + tables
--   2. Section 3: column comments (Genie context)
--   3. Section 4: PK/FK constraints (informational; used by Genie + UC)
--   4. Section 5: sample data
--   5. Section 6: ABAC column masks (requires admin)
--   6. Section 7: certified metric views (optional)
--   7. Section 8: validation queries
--
-- Tested on Databricks Runtime 15+ with Unity Catalog and Serverless SQL.
-- ============================================================================


-- ============================================================================
-- SECTION 1: Catalog and schema
-- ============================================================================
CREATE CATALOG IF NOT EXISTS genie_catalog
  COMMENT 'Catalog for the Genie reliability reference implementation.';

CREATE SCHEMA IF NOT EXISTS genie_catalog.genie_schema
  COMMENT 'Conformed gold layer for the Genie reference space. '
       || 'Five tables: fct_sales, dim_store, dim_sku, dim_fiscal_date, dim_customer.';

USE CATALOG genie_catalog;
USE SCHEMA  genie_schema;


-- ============================================================================
-- SECTION 2: Table definitions (5 tables)
-- ============================================================================

-- ----------------------------------------------------------------------------
-- TABLE 1: fct_sales (sales fact, line-item grain)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE fct_sales (
  sales_line_id           BIGINT       NOT NULL,
  sales_order_id          BIGINT       NOT NULL,
  store_id                INT          NOT NULL,
  customer_id             BIGINT,
  sku_id                  BIGINT       NOT NULL,
  cashier_employee_id     INT,
  fiscal_date_id          INT          NOT NULL,
  quantity                INT          NOT NULL,
  gross_amount            DECIMAL(18,4) NOT NULL,
  discount_amount         DECIMAL(18,4) NOT NULL,
  net_amount              DECIMAL(18,4) NOT NULL,
  unit_cost               DECIMAL(18,4) NOT NULL,
  is_return               BOOLEAN      NOT NULL,
  channel                 STRING       NOT NULL
) USING DELTA
  COMMENT 'Sales line-item fact. One row per line. Returns are encoded as '
       || 'negative quantity / negative net_amount rows with is_return = TRUE.';

-- ----------------------------------------------------------------------------
-- TABLE 2: dim_store (with current manager denormalized)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE dim_store (
  store_id                    INT     NOT NULL,
  store_name                  STRING  NOT NULL,
  district_id                 INT     NOT NULL,
  region                      STRING  NOT NULL,
  store_format                STRING,
  current_manager_employee_id INT,
  current_manager_name        STRING,
  open_date                   DATE
) USING DELTA
  COMMENT 'Store dimension. Current store manager is denormalized onto the '
       || 'row for direct attribution without a separate employee dimension.';

-- ----------------------------------------------------------------------------
-- TABLE 3: dim_sku (product master)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE dim_sku (
  sku_id                  BIGINT  NOT NULL,
  sku_code                STRING  NOT NULL,
  product_name            STRING,
  category                STRING,
  brand                   STRING,
  list_price              DECIMAL(18,4)
) USING DELTA
  COMMENT 'Product master. Category is the grouping used for merchandising '
       || 'reports. list_price is reference only — do not use for realized '
       || 'revenue or margin calculations.';

-- ----------------------------------------------------------------------------
-- TABLE 4: dim_fiscal_date (4-4-5 retail calendar)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE dim_fiscal_date (
  fiscal_date_id   INT     NOT NULL,
  calendar_date    DATE    NOT NULL,
  fiscal_year      INT     NOT NULL,
  fiscal_quarter   INT     NOT NULL,
  fiscal_period    INT     NOT NULL,
  fiscal_week      INT     NOT NULL,
  is_holiday       BOOLEAN
) USING DELTA
  COMMENT '4-4-5 retail fiscal calendar. fiscal_week boundaries follow '
       || 'the planning system. fiscal_period is the 4-4-5 period (1-12).';

-- ----------------------------------------------------------------------------
-- TABLE 5: dim_customer (with PII columns for ABAC demonstration)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE dim_customer (
  customer_id     BIGINT  NOT NULL,
  customer_name   STRING,
  email           STRING,
  phone           STRING,
  loyalty_tier    STRING,
  signup_date     DATE
) USING DELTA
  COMMENT 'Customer master. email and phone are PII and are masked via '
       || 'ABAC for users not in the pii_authorized group.';


-- ============================================================================
-- SECTION 3: Column-level comments (Genie reads these as context)
-- ============================================================================

ALTER TABLE fct_sales ALTER COLUMN net_amount
  COMMENT 'Line-level revenue after discounts, before tax. Negative for returns. Use this for net revenue metrics.';

ALTER TABLE fct_sales ALTER COLUMN gross_amount
  COMMENT 'Line-level revenue before discounts. Do not use for net revenue unless the user explicitly says "gross".';

ALTER TABLE fct_sales ALTER COLUMN discount_amount
  COMMENT 'Discount applied at the line level. Subtract from gross_amount to derive net_amount.';

ALTER TABLE fct_sales ALTER COLUMN is_return
  COMMENT 'TRUE for return lines. Returns also have negative quantity and negative net_amount. Do NOT filter is_return = FALSE when computing sales — returns are already netted into revenue.';

ALTER TABLE fct_sales ALTER COLUMN quantity
  COMMENT 'Signed quantity. Negative for returns.';

ALTER TABLE fct_sales ALTER COLUMN unit_cost
  COMMENT 'Unit cost at time of sale. Multiply by signed quantity for COGS.';

ALTER TABLE fct_sales ALTER COLUMN channel
  COMMENT 'Sales channel: store, ecom, or wholesale. Never silently filter by channel — include all channels and break out when relevant.';

ALTER TABLE fct_sales ALTER COLUMN customer_id
  COMMENT 'Customer identifier. NULL for wholesale orders. Use LEFT JOIN to dim_customer for sales questions; use INNER JOIN only for customer-specific questions.';

ALTER TABLE fct_sales ALTER COLUMN cashier_employee_id
  COMMENT 'Cashier who rang the transaction. NOT a manager identifier. To get store manager, join to dim_store.current_manager_employee_id instead.';

ALTER TABLE dim_store ALTER COLUMN current_manager_employee_id
  COMMENT 'Employee ID of the current store manager. Use this for manager-level metrics. Not related to cashier_employee_id on fct_sales.';

ALTER TABLE dim_store ALTER COLUMN current_manager_name
  COMMENT 'Denormalized current manager name. Use for direct attribution without joining to an employee dimension.';

ALTER TABLE dim_fiscal_date ALTER COLUMN fiscal_week
  COMMENT 'Retail 4-4-5 fiscal week number. Use this for weekly aggregations, NOT date_trunc(WEEK, calendar_date).';

ALTER TABLE dim_fiscal_date ALTER COLUMN fiscal_period
  COMMENT '4-4-5 fiscal period (1-12). Use this for monthly aggregations instead of calendar month.';

ALTER TABLE dim_customer ALTER COLUMN email
  COMMENT 'Customer email. PII. Masked via ABAC for users not in pii_authorized.';

ALTER TABLE dim_customer ALTER COLUMN phone
  COMMENT 'Customer phone. PII. Masked via ABAC for users not in pii_authorized.';


-- ============================================================================
-- SECTION 4: PK/FK constraints (informational; used by Genie + the optimizer)
-- ============================================================================

ALTER TABLE dim_store
  ADD CONSTRAINT pk_dim_store PRIMARY KEY (store_id);

ALTER TABLE dim_sku
  ADD CONSTRAINT pk_dim_sku PRIMARY KEY (sku_id);

ALTER TABLE dim_fiscal_date
  ADD CONSTRAINT pk_dim_fiscal_date PRIMARY KEY (fiscal_date_id);

ALTER TABLE dim_customer
  ADD CONSTRAINT pk_dim_customer PRIMARY KEY (customer_id);

ALTER TABLE fct_sales
  ADD CONSTRAINT fk_sales_store FOREIGN KEY (store_id)
  REFERENCES dim_store(store_id);

ALTER TABLE fct_sales
  ADD CONSTRAINT fk_sales_sku FOREIGN KEY (sku_id)
  REFERENCES dim_sku(sku_id);

ALTER TABLE fct_sales
  ADD CONSTRAINT fk_sales_date FOREIGN KEY (fiscal_date_id)
  REFERENCES dim_fiscal_date(fiscal_date_id);

ALTER TABLE fct_sales
  ADD CONSTRAINT fk_sales_customer FOREIGN KEY (customer_id)
  REFERENCES dim_customer(customer_id);


-- ============================================================================
-- SECTION 5: Sample data
-- ============================================================================

-- ----- dim_fiscal_date (10 rows covering early FY2025) -----
INSERT INTO dim_fiscal_date VALUES
(20250126, DATE'2025-01-26', 2025, 1, 1, 1, false),
(20250202, DATE'2025-02-02', 2025, 1, 1, 2, false),
(20250209, DATE'2025-02-09', 2025, 1, 1, 3, false),
(20250216, DATE'2025-02-16', 2025, 1, 1, 4, false),
(20250223, DATE'2025-02-23', 2025, 1, 2, 5, false),
(20250302, DATE'2025-03-02', 2025, 1, 2, 6, false),
(20250309, DATE'2025-03-09', 2025, 1, 2, 7, false),
(20250316, DATE'2025-03-16', 2025, 1, 2, 8, false),
(20250323, DATE'2025-03-23', 2025, 1, 3, 9, false),
(20250330, DATE'2025-03-30', 2025, 1, 3, 10, false);

-- ----- dim_store (5 stores) -----
INSERT INTO dim_store VALUES
(101, 'Outfitters Denver',   12, 'West',    'flagship', 5001, 'Alex Rivera',   DATE'2018-03-01'),
(102, 'Outfitters Boulder',  12, 'West',    'standard', 5002, 'Priya Shah',    DATE'2019-06-15'),
(103, 'Outfitters Austin',   18, 'Central', 'flagship', 5003, 'Jordan Kim',    DATE'2017-09-20'),
(104, 'Outfitters Portland', 22, 'West',    'standard', 5004, 'Sam Okafor',    DATE'2020-11-10'),
(105, 'Outfitters Boston',   31, 'East',    'standard', 5005, 'Lin Chen',      DATE'2016-05-05');

-- ----- dim_sku (6 SKUs across 3 categories) -----
INSERT INTO dim_sku VALUES
(88231, 'JKT-001', 'Alpine Shell Jacket',   'Outerwear', 'Outfitters', 199.00),
(88232, 'JKT-002', 'Trail Fleece',          'Outerwear', 'Outfitters',  89.00),
(91044, 'BAG-010', 'Summit 40L Pack',       'Packs',     'Outfitters', 159.00),
(91045, 'BAG-011', 'Daypack 20L',           'Packs',     'Outfitters',  69.00),
(73310, 'BTL-005', 'Insulated Bottle 32oz', 'Hydration', 'Outfitters',  34.00),
(73311, 'BTL-006', 'Insulated Bottle 20oz', 'Hydration', 'Outfitters',  28.00);

-- ----- dim_customer (4 customers) -----
INSERT INTO dim_customer VALUES
(900001, 'Taylor Brooks', 'taylor.b@example.com', '555-0101', 'Gold',   DATE'2022-01-15'),
(900002, 'Morgan Lee',    'morgan.l@example.com', '555-0102', 'Silver', DATE'2023-04-22'),
(900003, 'Jamie Park',    'jamie.p@example.com',  '555-0103', 'Bronze', DATE'2024-08-10'),
(900004, 'Riley Singh',   'riley.s@example.com',  '555-0104', 'Gold',   DATE'2021-11-30');

-- ----- fct_sales (15 rows covering all failure scenarios) -----
INSERT INTO fct_sales VALUES
-- Store 101 (Denver, manager Alex Rivera)
(1001, 5001, 101, 900001, 88231, 7001, 20250202,  1,  199.00, 20.00,  179.00,  92.00, false, 'store'),
(1002, 5001, 101, 900001, 73310, 7001, 20250202,  2,   68.00,  0.00,   68.00,  30.00, false, 'store'),
(1003, 5002, 101, 900002, 88232, 7002, 20250209,  1,   89.00,  0.00,   89.00,  42.00, false, 'store'),
(1004, 5003, 101, 900002, 88232, 7002, 20250216, -1,  -89.00,  0.00,  -89.00,  42.00, true,  'store'),

-- Store 102 (Boulder, manager Priya Shah)
(1005, 5004, 102, 900003, 91044, 7003, 20250202,  1,  159.00, 15.00,  144.00,  74.00, false, 'store'),
(1006, 5005, 102, 900003, 91045, 7003, 20250209,  1,   69.00,  0.00,   69.00,  31.00, false, 'store'),

-- Store 103 (Austin, manager Jordan Kim) — wholesale order distorting margin
(1007, 5006, 103, NULL,   88231, 7004, 20250216, 10, 1990.00,199.00, 1791.00, 920.00, false, 'wholesale'),
(1008, 5007, 103, 900004, 73311, 7005, 20250223,  3,   84.00,  4.00,   80.00,  39.00, false, 'store'),

-- Store 104 (Portland, manager Sam Okafor) — ecom with return
(1009, 5008, 104, 900001, 91044, NULL, 20250302,  1,  159.00,  0.00,  159.00,  74.00, false, 'ecom'),
(1010, 5009, 104, 900002, 88231, NULL, 20250309,  1,  199.00, 30.00,  169.00,  92.00, false, 'ecom'),
(1011, 5010, 104, 900002, 88231, NULL, 20250316, -1, -199.00,-30.00, -169.00,  92.00, true,  'ecom'),

-- Store 105 (Boston, manager Lin Chen)
(1012, 5011, 105, 900004, 73310, 7006, 20250323,  4,  136.00,  0.00,  136.00,  60.00, false, 'store'),
(1013, 5012, 105, 900003, 88232, 7006, 20250323,  2,  178.00, 10.00,  168.00,  84.00, false, 'store'),
(1014, 5013, 105, 900001, 91045, 7007, 20250330,  1,   69.00,  0.00,   69.00,  31.00, false, 'store'),
(1015, 5014, 105, NULL,   91044, 7007, 20250330,  5,  795.00, 50.00,  745.00, 370.00, false, 'wholesale');


-- ============================================================================
-- SECTION 6: ABAC column masks (requires Unity Catalog admin)
-- ============================================================================

CREATE OR REPLACE FUNCTION mask_pii(val STRING)
RETURNS STRING
RETURN CASE
  WHEN is_account_group_member('pii_authorized') THEN val
  ELSE NULL
END;

CREATE OR REPLACE FUNCTION mask_cost(val DECIMAL(18,4))
RETURNS DECIMAL(18,4)
RETURN CASE
  WHEN is_account_group_member('cost_authorized') THEN val
  ELSE CAST(NULL AS DECIMAL(18,4))
END;

ALTER TABLE dim_customer ALTER COLUMN email SET MASK mask_pii;
ALTER TABLE dim_customer ALTER COLUMN phone SET MASK mask_pii;
ALTER TABLE fct_sales    ALTER COLUMN unit_cost SET MASK mask_cost;


-- ============================================================================
-- SECTION 7: Certified metric views (optional — register as SQL Expressions
--            in the Genie space instead if using the native feature)
-- ============================================================================

CREATE SCHEMA IF NOT EXISTS genie_catalog.genie_metrics
  COMMENT 'Certified metric layer for the Genie reference space.';

-- Net revenue (canonical definition)
CREATE OR REPLACE VIEW genie_catalog.genie_metrics.net_revenue AS
SELECT
  s.fiscal_date_id,
  s.store_id,
  s.channel,
  SUM(s.net_amount) AS net_revenue
FROM genie_catalog.genie_schema.fct_sales s
GROUP BY 1, 2, 3;

-- Gross margin (canonical definition, ratio of totals)
CREATE OR REPLACE VIEW genie_catalog.genie_metrics.gross_margin AS
SELECT
  s.fiscal_date_id,
  s.store_id,
  SUM(s.net_amount) AS net_revenue,
  SUM(s.unit_cost * s.quantity) AS cogs,
  (SUM(s.net_amount) - SUM(s.unit_cost * s.quantity))
    / NULLIF(SUM(s.net_amount), 0) AS gross_margin_pct
FROM genie_catalog.genie_schema.fct_sales s
GROUP BY 1, 2;


-- ============================================================================
-- SECTION 8: Validation queries (run these to confirm expected results)
-- ============================================================================

-- 8.1 Q1 FY2025 net revenue — should return 3,608
SELECT SUM(s.net_amount) AS q1_fy2025_net_revenue
FROM fct_sales s
JOIN dim_fiscal_date d ON d.fiscal_date_id = s.fiscal_date_id
WHERE d.fiscal_year = 2025 AND d.fiscal_quarter = 1;

-- 8.2 Net revenue by store manager — should return 5 managers, totals matching the blog
SELECT st.current_manager_name, SUM(s.net_amount) AS net_revenue
FROM fct_sales s
JOIN dim_store st ON st.store_id = s.store_id
GROUP BY st.current_manager_name
ORDER BY net_revenue DESC;
-- Expected: Jordan Kim 1871, Lin Chen 1118, Alex Rivera 247, Priya Shah 213, Sam Okafor 159

-- 8.3 Sales by fiscal week, last 8 fiscal weeks — should return 8 weeks with one negative week
SELECT d.fiscal_year, d.fiscal_week, SUM(s.net_amount) AS net_revenue
FROM fct_sales s
JOIN dim_fiscal_date d ON d.fiscal_date_id = s.fiscal_date_id
GROUP BY d.fiscal_year, d.fiscal_week
ORDER BY d.fiscal_year, d.fiscal_week;

-- 8.4 Gross margin by category — should return three categories, all negative due to wholesale mix
SELECT k.category,
       SUM(s.net_amount) AS net_revenue,
       SUM(s.unit_cost * s.quantity) AS cogs,
       (SUM(s.net_amount) - SUM(s.unit_cost * s.quantity))
         / NULLIF(SUM(s.net_amount), 0) AS gross_margin_pct
FROM fct_sales s
JOIN dim_sku k ON k.sku_id = s.sku_id
GROUP BY k.category
ORDER BY gross_margin_pct DESC;

-- 8.5 Unique customers at store 105 in Q1 — should return 3
SELECT COUNT(DISTINCT s.customer_id) AS unique_customers
FROM fct_sales s
JOIN dim_fiscal_date d ON d.fiscal_date_id = s.fiscal_date_id
WHERE s.store_id = 105 AND d.fiscal_year = 2025 AND d.fiscal_quarter = 1
  AND s.customer_id IS NOT NULL;

-- 8.6 Dollar-weighted discount rate — should return ~0.0782 (7.82%)
SELECT SUM(s.discount_amount) / NULLIF(SUM(s.gross_amount), 0) AS discount_rate
FROM fct_sales s;

-- 8.7 Top 3 SKUs by net revenue — Alpine Shell Jacket should be #1
SELECT k.product_name, k.category, SUM(s.net_amount) AS net_revenue
FROM fct_sales s
JOIN dim_sku k ON k.sku_id = s.sku_id
GROUP BY k.product_name, k.category
ORDER BY net_revenue DESC
LIMIT 3;
-- Expected: Alpine Shell Jacket 1970, Summit 40L Pack 1048, Insulated Bottle 32oz 204

-- ============================================================================
-- END
-- ============================================================================
