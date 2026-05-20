# Databricks Genie Reliability — Reference Implementation

A runnable reference for moving Databricks Genie from a pilot toy to a production analytics layer. Includes the schema, sample data, column comments, declared joins, ABAC masks, and certified metric views from the companion Medium article:

📖 **[How to Make Databricks Genie Reliable Enough for Production Analytics](#)** *(link to your published post)*

This repo lets you reproduce every failure scenario and every fix described in the article on your own Databricks workspace in under 10 minutes.

---

## What's in here

```
.
├── genie_reliability_setup.sql   # Single-file runnable notebook (start here)
├── README.md                     # This file
└── docs/
    └── images/                   # Screenshots referenced by the Medium post
```

The `genie_reliability_setup.sql` file is self-contained and idempotent. It:

1. Creates `genie_catalog.genie_schema` and `genie_catalog.genie_metrics`
2. Creates five conformed tables (`fct_sales`, `dim_store`, `dim_sku`, `dim_fiscal_date`, `dim_customer`)
3. Applies column-level comments that Genie reads as context
4. Declares PK/FK constraints
5. Loads 35 rows of sample data covering every scenario in the post
6. Creates two ABAC column-mask functions and applies them
7. Creates two certified metric views (`net_revenue`, `gross_margin`)
8. Provides eight validation queries with expected results

---

## Prerequisites

- A Databricks workspace with **Unity Catalog enabled**
- **Serverless SQL warehouse** or a DBR 15+ cluster
- Permission to `CREATE CATALOG` (or use an existing catalog — see below)
- For Section 6 (ABAC masks): account-level admin to create the `pii_authorized` and `cost_authorized` groups

If you can't create a new catalog, edit lines 24–28 of the SQL file and substitute an existing catalog name. Everything downstream uses three-part naming so the rename propagates cleanly.

---

## Quick start

### Step 1 — Clone the repo

```bash
git clone https://github.com/<your-org>/databricks-genie-reliability.git
cd databricks-genie-reliability
```

### Step 2 — Open in Databricks

Either:

- Import `genie_reliability_setup.sql` as a notebook via **Workspace → Import → File**, or
- Use the **Databricks CLI**:

```bash
databricks workspace import \
  --language SQL \
  --format SOURCE \
  --file genie_reliability_setup.sql \
  /Users/<your-email>/genie_reliability_setup
```

### Step 3 — Run sections in order

The file is structured in eight sections. Run them sequentially:

| Section | Purpose | Requires |
|---|---|---|
| 1 | Catalog + schema creation | `CREATE CATALOG` |
| 2 | Five table definitions | `CREATE TABLE` |
| 3 | Column-level comments | `ALTER TABLE` |
| 4 | PK/FK constraints | `ALTER TABLE` |
| 5 | Sample data load | `INSERT` |
| 6 | ABAC column masks | UC admin |
| 7 | Certified metric views | `CREATE VIEW` |
| 8 | Validation queries | `SELECT` |

If you don't have admin rights for Section 6, skip it. The Genie space will still work — PII just won't be masked, which is fine for a sandbox.

### Step 4 — Create the Genie space

Once the data is loaded:

1. Navigate to **Genie Spaces → New Space**
2. Select your serverless SQL warehouse
3. Add the five tables under `genie_catalog.genie_schema`
4. Open **Configure → Instructions** and populate the five panels using the content blocks in `docs/instructions/` (see the Medium post for the full text of each panel)
5. Run the regression benchmark from `docs/benchmarks/regression_set.yml` *(coming soon)*

### Step 5 — Validate

Run the queries in **Section 8** of the SQL file. You should see exactly these results:

| Query | Expected |
|---|---|
| 8.1 — Q1 FY2025 net revenue | `3,608.00` |
| 8.2 — Net revenue by store manager | Jordan Kim 1,871; Lin Chen 1,118; Alex Rivera 247; Priya Shah 213; Sam Okafor 159 |
| 8.3 — Sales by fiscal week | 9 weeks, week 8 = `-169.00` (returns artifact) |
| 8.4 — Gross margin by category | Outerwear `-342.47%`; Packs `-73.69%`; Hydration `-46.83%` |
| 8.5 — Unique customers at store 105 in Q1 | `3` |
| 8.6 — Dollar-weighted discount rate | `7.63%` |
| 8.7 — Top 3 SKUs by net revenue | Alpine Shell Jacket `1,970`; Summit 40L Pack `1,048`; Insulated Bottle 32oz `204` |

If your numbers match, the environment is correctly configured.

---

## Reproducing the blog's failure scenarios

The sample dataset is deliberately small (15 sales rows) but carefully constructed so that every failure pattern in the Medium post is reproducible:

| Failure scenario | Where it shows up in the data |
|---|---|
| **Wrong revenue column** (gross vs net) | The 11% wholesale discount on `sales_line_id 1007` creates a meaningful gross/net gap. |
| **Phantom join** (cashier as manager) | `cashier_employee_id` (7001–7007) vs `current_manager_employee_id` (5001–5005). Different ID ranges, so the bad join returns zero rows — Genie's failure mode is silent emptiness. |
| **ISO vs fiscal week** | Returns on `2025-03-16` create a negative net_amount that crosses an ISO-week boundary but not a fiscal-week boundary. |
| **Margin from row averages vs ratio of totals** | The wholesale row (1007) has a 920 unit_cost × 10 quantity = 9,200 COGS against 1,791 net revenue, producing the dramatic -342% Outerwear margin. |
| **Returns double-counted** | Sales lines 1004 and 1011 are returns encoded as negative quantity / negative net_amount. Filtering `is_return = false` inflates revenue. |
| **Channel-silent aggregation** | Alpine Shell Jacket has rows in `store`, `ecom`, AND `wholesale` channels in Q1. Channel mix is meaningful. |
| **PII exposure** | `dim_customer.email` and `phone` are populated and joinable through `customer_id`. ABAC masks demonstrate enforcement. |
| **Ambiguous "top N"** | Top 3 SKUs by units gives different ordering than top 3 by revenue. |
| **Period-over-period off by one** | Only 2025 data is loaded — period-over-period queries against last year correctly return NULL with explanation, demonstrating the structural correctness of the query rather than a data fabrication. |

---

## Customizing for your own environment

If you want to adapt this for a real client engagement, the substitutions are minimal:

- **Catalog name**: replace `genie_catalog` with your target catalog throughout
- **Schema name**: replace `genie_schema` with your conformed-gold schema name
- **Group names**: replace `pii_authorized` and `cost_authorized` with your existing access groups
- **Calendar**: the fiscal date dimension only covers FY2025 Q1. Extend it for your own time range, or replace with your existing calendar dimension
- **Industry-specific columns**: the schema is retail-shaped (channel, store_format, loyalty_tier). For other industries, the *patterns* matter more than the column names — keep one fact, signed-quantity returns, denormalized manager-style attributes on the dimension, and a single revenue column convention.

---

## What this repo does NOT include

To keep the example focused, several production necessities are out of scope:

- ❌ The 120-question regression benchmark (planned — see issues)
- ❌ Lakehouse Monitoring DDL for reconciliation tests against a GL
- ❌ A CI/CD pipeline for the semantic-model repo (GitHub Actions / Azure DevOps templates)
- ❌ The `governance.genie_failures` table DDL (it's a one-liner — see the post)
- ❌ Example contents of the five Genie Instructions panels (currently described in the post; will be added as YAML files)

These are documented in the Medium post but not implemented here. Contributions welcome.

---

## Architecture at a glance

```
┌─────────────────────────────────────────────────────────────────┐
│                       Genie Space                                │
│   ┌─────────────────────────────────────────────────────────┐   │
│   │  Instructions panels                                    │   │
│   │  ┌────────┐ ┌──────┐ ┌─────────────┐ ┌──────────────┐   │   │
│   │  │General │ │Joins │ │SQL          │ │SQL Queries & │   │   │
│   │  │        │ │      │ │Expressions  │ │Functions     │   │   │
│   │  └────────┘ └──────┘ └─────────────┘ └──────────────┘   │   │
│   └─────────────────────────────────────────────────────────┘   │
│   ┌─────────────────────────────────────────────────────────┐   │
│   │  Benchmarks (regression tests)                          │   │
│   └─────────────────────────────────────────────────────────┘   │
│   ┌─────────────────────────────────────────────────────────┐   │
│   │  Monitor (operational metrics)                          │   │
│   └─────────────────────────────────────────────────────────┘   │
└──────────────────────────────┬──────────────────────────────────┘
                               │
                               ▼
┌─────────────────────────────────────────────────────────────────┐
│       Unity Catalog: genie_catalog.genie_metrics                 │
│   ┌──────────────┐  ┌──────────────┐                            │
│   │ net_revenue  │  │ gross_margin │   (certified views)        │
│   └──────────────┘  └──────────────┘                            │
└──────────────────────────────┬──────────────────────────────────┘
                               │
                               ▼
┌─────────────────────────────────────────────────────────────────┐
│       Unity Catalog: genie_catalog.genie_schema                  │
│                                                                  │
│   ┌──────────────┐   ┌──────────────┐   ┌──────────────┐        │
│   │  fct_sales   │──▶│  dim_store   │   │  dim_sku     │        │
│   │              │   └──────────────┘   └──────────────┘        │
│   │              │   ┌──────────────┐   ┌──────────────┐        │
│   │              │──▶│dim_fiscal_   │   │ dim_customer │        │
│   │              │   │   date       │   │ (PII masked) │        │
│   └──────────────┘   └──────────────┘   └──────────────┘        │
│                                                                  │
│   • PK/FK constraints declared                                   │
│   • Column-level comments populated                              │
│   • ABAC masks on dim_customer.email/phone, fct_sales.unit_cost  │
└─────────────────────────────────────────────────────────────────┘
```

---

## Troubleshooting

**`Cannot create catalog: insufficient privileges`**
You need `CREATE CATALOG` on the metastore. Either ask a metastore admin, or substitute an existing catalog name throughout the SQL file.

**`is_account_group_member` returns FALSE for everyone**
The `pii_authorized` and `cost_authorized` groups need to exist at the account level (not the workspace level). Create them in the Databricks account console, then add yourself for testing.

**Validation queries return different numbers**
Re-run Section 5 from a clean slate. The `INSERT` statements are not idempotent — if you ran them twice, totals will double.

**`ALTER TABLE ... SET MASK` fails**
The masking function must exist in the same schema as the table, or you must use a fully-qualified function reference. Section 6 of the SQL file uses unqualified names because of the `USE SCHEMA` at the top; if you've changed schema context, re-run the `USE` statements first.

**Genie returns different SQL than the blog's "after" screenshots**
That's expected — Genie's generated SQL varies somewhat by session even with full instructions configured. The reliability test is whether the *result* is correct and consistent, not whether the SQL is byte-identical. Run the question 3–5 times. If you get the same answer with different SQL each time, the semantic layer is doing its job.

---

## Contributing

PRs welcome, especially for:

- A YAML/JSON dump of the five Genie Instructions panels for the reference space
- The 120-question regression benchmark in Genie Benchmarks YAML format
- Equivalent setups for non-retail industries (financial services, healthcare, manufacturing)
- Terraform / Asset Bundle versions of the catalog + schema + grants

Open an issue first for larger contributions so we can align on scope.

---

## License

MIT. Use this in production engagements freely. Attribution to the Medium post is appreciated but not required.

---

## Citation

If you reference this work in a blog, talk, or paper:

```
Sure, Satya. "How to Make Databricks Genie Reliable Enough for Production
Analytics." Medium, 2026. https://medium.com/@satya.r.sure/<post-slug>
```

---

## Related reading

- [Azure Databricks Security with Managed Identities](https://medium.com/@satya.r.sure/azure-databricks-security-with-managed-identities-a-credential-free-architecture-2e8ebfa2424d) — companion post on the security architecture that should sit underneath any Genie deployment
- [Databricks Genie documentation](https://docs.databricks.com/aws/en/genie)
- [Unity Catalog column masks](https://docs.databricks.com/aws/en/tables/column-mask)
- [Unity Catalog informational constraints](https://docs.databricks.com/aws/en/tables/constraints)
