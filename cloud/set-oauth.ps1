param(
  [Parameter(Mandatory = $true)][string]$File
)
$ErrorActionPreference = 'Stop'
$env:CLOUDFLARE_ACCOUNT_ID = '41fc71b7d3aadea287252f3aee532c31'
if (-not (Test-Path -LiteralPath $File)) { throw "Файл не найден: $File" }
wrangler pages secret bulk $File --project-name irontrack
Write-Output ("Готово. Проверка: https://irontrack-bq1.pages.dev/api/oauth/providers")
