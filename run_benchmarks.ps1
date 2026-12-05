param(
    [switch]$InMemory,
    [int]$Repeats = 5,
    [int]$RestPort = 8080,
    [int]$GrpcPort = 9090
)

$ErrorActionPreference = "Stop"
$project = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $project

$javaCommand = Get-Command java.exe -ErrorAction SilentlyContinue
if (-not $javaCommand) { throw "Java 21 was not found on PATH." }
$java = $javaCommand.Source

$mavenCandidates = @()
$mavenCommand = Get-Command mvn.cmd -ErrorAction SilentlyContinue
if ($mavenCommand) { $mavenCandidates += $mavenCommand.Source }
$mavenCandidates += "C:\Program Files\JetBrains\IntelliJ IDEA 2026.2.2\plugins\maven-plugin\lib\maven3\bin\mvn.cmd"
$maven = $mavenCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $maven) { throw "Maven was not found. Run this from IntelliJ's bundled Maven or install Maven." }

Write-Host "Building project..." -ForegroundColor Cyan
& $maven "-Dmaven.repo.local=$env:USERPROFILE\.m2\repository" "-Pgrpc-java" package "-DskipTests" "-q"
if ($LASTEXITCODE -ne 0) { throw "Maven build failed." }

$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$output = Join-Path $project "results\easy-benchmark-$stamp"
New-Item -ItemType Directory -Force $output | Out-Null
$serverLog = Join-Path $output "server.log"
$cp = Join-Path $project "target\classes;lib\*"

$occupied = Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
    Where-Object { $_.LocalPort -eq $RestPort -or $_.LocalPort -eq $GrpcPort }
if ($occupied) {
    $ports = ($occupied | Select-Object -ExpandProperty LocalPort -Unique) -join ", "
    throw "Benchmark ports are already in use: $ports. Stop the existing server or use -RestPort and -GrpcPort."
}

if (-not $InMemory -and -not $env:POSTGRES_PASSWORD) {
    $secure = Read-Host "PostgreSQL password" -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { $env:POSTGRES_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}

$serverArguments = @(
    "-Dsun.net.httpserver.nodelay=true", "-Xmx2g", "-cp", $cp,
    "kz.kbtu.pastebin.ServerMain", "--protocol", "both",
    "--grpc-port", "$GrpcPort", "--rest-port", "$RestPort", "--threads", "16"
)
if (-not $InMemory) {
    $serverArguments += @(
        "--postgres-url", "jdbc:postgresql://localhost:5432/pastebin",
        "--postgres-user", "postgres", "--blob-dir", "data/blobs"
    )
}

$serverErrorLog = Join-Path $output "server.err"
$server = Start-Process -FilePath $java -ArgumentList $serverArguments -WorkingDirectory $project `
    -RedirectStandardOutput $serverLog -RedirectStandardError $serverErrorLog -WindowStyle Hidden -PassThru

try {
    $ready = $false
    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep -Seconds 1
        if ($server.HasExited) {
            $log = if (Test-Path $serverLog) { Get-Content $serverLog -Raw } else { "" }
            $errorLog = if (Test-Path $serverErrorLog) { Get-Content $serverErrorLog -Raw } else { "" }
            throw "Server stopped during startup.`n$log`n$errorLog"
        }
        $restReady = Test-NetConnection -ComputerName 127.0.0.1 -Port $RestPort -InformationLevel Quiet -WarningAction SilentlyContinue
        $grpcReady = Test-NetConnection -ComputerName 127.0.0.1 -Port $GrpcPort -InformationLevel Quiet -WarningAction SilentlyContinue
        if ($restReady -and $grpcReady) {
            $ready = $true
            break
        }
    }
    if (-not $ready) {
        $serverLogText = if (Test-Path $serverLog) { Get-Content $serverLog -Raw } else { "" }
        $serverErrorText = if (Test-Path $serverErrorLog) { Get-Content $serverErrorLog -Raw } else { "" }
        throw "Server did not become ready within 30 seconds.`n$serverLogText`n$serverErrorText"
    }

    $common = @("--host", "127.0.0.1", "--grpc-port", "$GrpcPort", "--rest-port", "$RestPort")
    Write-Host "Running throughput benchmark..." -ForegroundColor Cyan
    & $java "-Xmx1g" "-cp" $cp "kz.kbtu.pastebin.bench.Benchmark" "throughput" @common "--out" (Join-Path $output "throughput")
    if ($LASTEXITCODE -ne 0) { throw "Throughput benchmark failed." }

    Write-Host "Running $Repeats repeated mixed benchmarks..." -ForegroundColor Cyan
    & $java "-Xmx1g" "-cp" $cp "kz.kbtu.pastebin.bench.Benchmark" "mixed" @common "--repeats" $Repeats "--out" (Join-Path $output "mixed")
    if ($LASTEXITCODE -ne 0) { throw "Mixed benchmark failed." }

    Write-Host "`nThroughput results" -ForegroundColor Green
    Import-Csv (Join-Path $output "throughput\throughput.csv") |
        Select-Object protocol, operation, payload_bytes, requests_per_s, p50_ms, p99_ms, errors |
        Format-Table -AutoSize

    Write-Host "Mixed benchmark results" -ForegroundColor Green
    $mixedRows = foreach ($file in Get-ChildItem (Join-Path $output "mixed") -Filter "mixed.csv" -Recurse | Sort-Object FullName) {
        $runName = $file.Directory.Name
        if ($runName -eq "mixed") { $runName = "run-01" }
        Import-Csv $file.FullName | ForEach-Object {
            $_ | Add-Member -NotePropertyName run -NotePropertyValue $runName -PassThru
        }
    }
    $mixedRows | Select-Object run, protocol, requests_per_s, p50_ms, p99_ms, errors | Format-Table -AutoSize
    Write-Host "`nCSV results saved to: $output" -ForegroundColor Yellow
}
finally {
    if ($server -and -not $server.HasExited) {
        $server.Kill()
        $server.WaitForExit()
    }
}
