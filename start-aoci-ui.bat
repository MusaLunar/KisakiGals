@echo off
setlocal EnableExtensions
set "REPO_DIR=%~dp0"
if "%REPO_DIR:~-1%"=="\" set "REPO_DIR=%REPO_DIR:~0,-1%"
set "ARG1=%~1"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; $repo=$env:REPO_DIR; $bin=$env:AOCI_BIN; if (-not $bin -or -not (Test-Path -LiteralPath $bin)) { if (Test-Path -LiteralPath 'E:\aoci\aoci.exe') { $bin='E:\aoci\aoci.exe' } else { $cmd=Get-Command aoci.exe -ErrorAction SilentlyContinue; if ($cmd) { $bin=$cmd.Source } } }; if (-not $bin -or -not (Test-Path -LiteralPath $bin)) { Write-Error 'aoci.exe not found (checked AOCI_BIN, E:\aoci\aoci.exe, PATH).'; exit 1 }; if ($env:ARG1 -ieq '--stop') { & $bin --repo $repo ui --stop; exit $LASTEXITCODE }; $raw = & $bin --repo $repo ui --detach --json; if ($LASTEXITCODE -ne 0) { Write-Error ('Failed to start AOCI UI: ' + ($raw -join ' ')); exit $LASTEXITCODE }; $url = (($raw -join [Environment]::NewLine) | ConvertFrom-Json).url; if (-not $url) { Write-Error 'Failed to parse AOCI UI URL.'; exit 1 }; Write-Host ('AOCI UI: ' + $url); Start-Process $url"
set "EXIT_CODE=%ERRORLEVEL%"
if not "%EXIT_CODE%"=="0" pause
endlocal & exit /b %EXIT_CODE%
