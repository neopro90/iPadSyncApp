param(
    [Parameter(Mandatory=$true, HelpMessage="URL repository GitHub của bạn, ví dụ: https://github.com/username/iPadSyncApp.git")]
    [string]$RepoUrl
)

$ErrorActionPreference = "Stop"
Set-Location -Path $PSScriptRoot

if (-not (Test-Path ".git")) {
    git init
}

git branch -M main
git add -A

$status = git status --porcelain
if ($status) {
    git commit -m "Initial commit: iPadSync native iOS 2-way SMB & Google Drive sync app"
}

$remotes = git remote
if ($remotes -contains "origin") {
    git remote set-url origin $RepoUrl
} else {
    git remote add origin $RepoUrl
}

Write-Host "Đang đẩy mã nguồn lên GitHub ($RepoUrl)..." -ForegroundColor Cyan
git push -u origin main

$cleanUrl = $RepoUrl -replace "\.git$", ""
Write-Host ""
Write-Host "Đã đẩy thành công! Mở đường dẫn dưới đây để chờ ~3 phút và tải file iPadSync.ipa:" -ForegroundColor Green
Write-Host "$cleanUrl/actions" -ForegroundColor Yellow
