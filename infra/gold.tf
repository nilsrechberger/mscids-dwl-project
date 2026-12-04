# Gold layer: star schema (facts and dimensions) as Iceberg tables, built with
# Athena from the Silver tables. Design: docs/gold_star_schema.md.
#
# Terraform owns only the Glue database. The tables are created with Athena
# DDL (CREATE TABLE / CTAS), like Silver, because Athena sets up the Iceberg
# metadata. Data is stored below the existing data lake prefix gold/.

resource "aws_glue_catalog_database" "gold" {
  name        = "${local.catalog_prefix}_gold"
  description = "Gold layer of the ${var.environment} data warehouse: star schema (facts and dimensions) as Iceberg tables built from Silver."
}
