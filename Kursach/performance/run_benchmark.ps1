param(
    [int]$Rows = 100000,
    [string]$Database = "online_store",
    [string]$User = "online_store_owner"
)

$ErrorActionPreference = "Stop"
$Psql = Get-Command psql -ErrorAction SilentlyContinue
if (-not $Psql) {
    throw "psql was not found. Install PostgreSQL client tools or run the benchmark in the db container."
}
if ($Rows -lt 100000) {
    throw "The benchmark must generate at least 100000 rows."
}

$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
& $Psql.Source -v ON_ERROR_STOP=1 -v "rows=$Rows" -U $User -d $Database -f (Join-Path $ScriptRoot "generate_scale.sql")
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& $Psql.Source -v ON_ERROR_STOP=1 -U $User -d $Database -f (Join-Path $ScriptRoot "explain_comparison.sql")
exit $LASTEXITCODE
