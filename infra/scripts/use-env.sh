# Select the Terraform environment for this shell. Must be sourced:
#
#   source infra/scripts/use-env.sh test
#   source infra/scripts/use-env.sh prod
#
# test uses the default working directory infra/.terraform.
# prod uses its own TF_DATA_DIR (default $HOME/tf-data-prod, override with
# DWL_PROD_DATA_DIR) and reuses the providers of infra/.terraform as plugin
# cache, so the 1 GB CloudShell home holds the AWS provider only once.
# Afterwards the script prints the data bucket of the active state, which must
# contain the environment name before any plan or apply.

if [ -n "${BASH_SOURCE[0]:-}" ] && [ "${BASH_SOURCE[0]}" = "$0" ]; then
  echo "Bitte mit 'source' aufrufen: source infra/scripts/use-env.sh test|prod" >&2
  exit 2
fi

_dwl_env="${1:-}"
_dwl_infra="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"

case "$_dwl_env" in
  test)
    unset TF_DATA_DIR TF_PLUGIN_CACHE_DIR
    _dwl_data_dir="$_dwl_infra/.terraform"
    ;;
  prod)
    export TF_DATA_DIR="${DWL_PROD_DATA_DIR:-$HOME/tf-data-prod}"
    export TF_PLUGIN_CACHE_DIR="$_dwl_infra/.terraform/providers"
    _dwl_data_dir="$TF_DATA_DIR"
    ;;
  *)
    echo "Usage: source infra/scripts/use-env.sh test|prod" >&2
    unset _dwl_env _dwl_infra
    return 2
    ;;
esac

echo "Umgebung: $_dwl_env"
echo "TF_DATA_DIR=${TF_DATA_DIR:-<default: infra/.terraform>}"

if [ ! -f "$_dwl_data_dir/terraform.tfstate" ]; then
  _dwl_state_bucket="$(sed -n 's/^state_bucket_name *= *"\(.*\)".*/\1/p' "$_dwl_infra/environments/$_dwl_env.tfvars" 2>/dev/null)"
  echo "Noch nicht initialisiert. Einmalig ausfuehren:"
  echo "  terraform -chdir=\"$_dwl_infra\" init \\"
  echo "    -backend-config=\"bucket=${_dwl_state_bucket:-<state-bucket>}\" \\"
  echo "    -backend-config=\"key=terraform/$_dwl_env/terraform.tfstate\" \\"
  echo "    -backend-config=\"region=us-east-1\""
else
  _dwl_bucket="$(terraform -chdir="$_dwl_infra" output -raw data_lake_bucket_name 2>/dev/null)"
  echo "Data bucket: ${_dwl_bucket:-<keine Ausgabe>}"
  case "$_dwl_bucket" in
    *"-$_dwl_env-"*) echo "OK: State passt zu $_dwl_env." ;;
    *) echo "WARNUNG: Bucket passt nicht zu $_dwl_env. Kein plan/apply, bis das geklaert ist." >&2 ;;
  esac
fi

unset _dwl_env _dwl_infra _dwl_data_dir _dwl_state_bucket _dwl_bucket
