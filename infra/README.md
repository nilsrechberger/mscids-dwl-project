# AWS Data Lake IaC

Terraform for the AWS data lake and its runtime. Each environment (`test`, `prod`) is a separate stack: all resource names contain `var.environment`, and the S3 backend is configured per environment at `terraform init` (partial backend configuration in `backend.tf`).

## Resources

- S3 data-lake bucket with `raw/`, `reference/`, `silver/` and `gold/` prefixes (versioning, encryption, public-access block, lifecycle rules);
- optional Terraform state bucket (`create_state_bucket`, normally bootstrapped separately);
- least-privilege S3 policy for the loader;
- ECR repository (immutable tags, scan on push), Lambda execution role and CloudWatch log group;
- when `lambda_image_uri` is set: the Lambda container function and the Step Functions workflows `loader` (batched sources) `istdaten-sync` (Ist-Daten v2 CKAN sync) and `istdaten-archive` (one-off historical import from the monthly ZIP archives, started manually) `weather-backfill` (one-off monthly weather history within the Open-Meteo limits, started manually) `silver-istdaten` (daily Silver build with Athena into an Iceberg table) and `silver-weather` (daily Silver weather build, one raw run at a time), plus a weekly rule for the stop reference `service_points`;
- daily EventBridge rules (`eventbridge_schedule_enabled`, disabled by default);
- SNS alarm topic, CloudWatch alarms and a monthly budget (`alarm_emails`, `monthly_budget_usd`);
- Glue Data Catalog database `<project>_<environment>_raw` with the raw Ist-Daten table (partition projection on `dt`) and the Athena workgroup `<project>-<environment>` (results under `athena-results/`, expiring after `athena_results_expiration_days`, scan limit `athena_bytes_scanned_cutoff`). Query patterns: [`../sql/README.md`](../sql/README.md).

Secrets are never Terraform values: the CKAN API key is created manually in Secrets Manager and passed by ARN (`ckan_api_key_secret_arn`). Details and the deployment sequence: [`runtime.md`](runtime.md).

## Local validation

From the repository root:

```bash
terraform -chdir=infra fmt -check -recursive
terraform -chdir=infra init -backend=false
terraform -chdir=infra validate
terraform -chdir=infra plan -var-file=environments/test.tfvars.example
```

The example variables contain no credentials and the placeholder bucket name must not be applied.

## Working in CloudShell

The team plans and applies from AWS CloudShell (us-east-1). Everyone signs in through the same SSO role session, so the CloudShell home directory (1 GB, persistent) is shared: one repository clone, one set of variable files, one Terraform working directory per environment. Announce every `plan`/`apply` in the team chat, because two people working at the same time see each other's files and state.

- **Variables:** `environments/test.tfvars` and `environments/prod.tfvars` exist only in CloudShell (gitignored). Templates: `test.tfvars.example`, `prod.tfvars.example`.
- **State:** one S3 backend per environment, key `terraform/<environment>/terraform.tfstate` in the state bucket, locked with `use_lockfile`.
- **Terraform binary:** install it outside the home directory (for example `/usr/local/bin`) and reinstall it from `~/.bashrc`, because everything outside the home is reset when CloudShell restarts. The AWS provider alone takes about 770 MB of the 1 GB home.
- **Select the environment** before every `plan`/`apply` and check the printed bucket:

  ```bash
  source infra/scripts/use-env.sh test   # or: prod
  ```

  `test` uses `infra/.terraform`; `prod` uses its own `TF_DATA_DIR` (`$HOME/tf-data-prod`) and reuses the test providers as plugin cache. If the directory is not initialised yet, the script prints the matching `terraform init` command.
- **Plans** go to `/tmp` (for example `terraform -chdir=infra plan -var-file=environments/prod.tfvars -out=/tmp/prod.plan`), never to the home directory.
- **Images** are pinned by digest. Prod runs the digest tested in test (promoted with `docker pull`/`tag`/`push`); see [`runtime.md`](runtime.md).

## Data-lake key contract

Run-based objects use the application contract:

```text
raw/<source>/dt=<observation_date>/run=<run_id>/part0000.json
raw/<source>/dt=<observation_date>/run=<run_id>/manifest_part0000.json
raw/<source>/dt=<observation_date>/run=<run_id>/manifest.json
raw/istdaten_v2/dt=<operating_day>/run=istdaten-v2-<day>-<hash12>/data.csv
raw/istdaten_v2/dt=<operating_day>/run=istdaten-v2-<day>-<hash12>/manifest.json
raw/service_points/dt=<load_date>/run=service-points-<date>-<md5_12>/data.csv
silver/service_points/service_points.tsv
```

`dt` is always the observation or operating day, never the ingestion date. The state-machine input contracts are documented in [`runtime.md`](runtime.md).
