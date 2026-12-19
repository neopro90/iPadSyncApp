@echo off
chcp 65001 >nul
echo Đang kiểm tra và tải bản iPadSync.ipa mới nhất từ GitHub Releases (neopro90/iPadSyncApp)...
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/neopro90/iPadSyncApp/releases/latest' -UseBasicParsing; " ^
  "$asset = $rel.assets | Where-Object { $_.name -eq 'iPadSync.ipa' } | Select-Object -First 1; " ^
  "if (-not $asset) { Write-Host 'Không tìm thấy iPadSync.ipa trong Release mới nhất!' -ForegroundColor Red; exit 1 }; " ^
  "Write-Host ('Đang tải ' + $rel.tag_name + ' (' + $asset.browser_download_url + ')...') -ForegroundColor Cyan; " ^
  "$ProgressPreference = 'SilentlyContinue'; " ^
  "Invoke-WebRequest -Uri $asset.browser_download_url -OutFile '%~dp0iPadSync.ipa' -UseBasicParsing; " ^
  "Write-Host 'Đã tải xong! Đang mở Sideloadly...' -ForegroundColor Green; " ^
  "(New-Object -ComObject Shell.Application).ShellExecute($env:LOCALAPPDATA + '\Sideloadly\sideloadly.exe', '\"%~dp0iPadSync.ipa\"', $env:LOCALAPPDATA + '\Sideloadly', 'open', 1)"
pause
