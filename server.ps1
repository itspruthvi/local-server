param(
    [string]$BindIp = "",
    [int]$Port = 8080,
    [string]$WebRoot = ""
)

$ErrorActionPreference = "Stop"

function Get-ConnectedIPv4 {
    $candidates = @()
    $interfaces = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()
    foreach ($nic in $interfaces) {
        if ($nic.OperationalStatus -ne [System.Net.NetworkInformation.OperationalStatus]::Up) { continue }
        if ($nic.NetworkInterfaceType -eq [System.Net.NetworkInformation.NetworkInterfaceType]::Loopback) { continue }
        if ($nic.NetworkInterfaceType -eq [System.Net.NetworkInformation.NetworkInterfaceType]::Tunnel) { continue }

        $props = $nic.GetIPProperties()
        $hasGateway = ($props.GatewayAddresses | Where-Object {
            $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and
            $_.Address.ToString() -ne "0.0.0.0"
        }).Count -gt 0

        foreach ($unicast in $props.UnicastAddresses) {
            if ($unicast.Address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { continue }
            $ip = $unicast.Address.ToString()
            if ($ip.StartsWith("127.") -or $ip.StartsWith("169.254.")) { continue }
            $candidates += [PSCustomObject]@{
                Ip         = $ip
                Name       = $nic.Name
                HasGateway = $hasGateway
                IsWireless = ($nic.NetworkInterfaceType -eq [System.Net.NetworkInformation.NetworkInterfaceType]::Wireless80211)
            }
        }
    }

    $preferred = $candidates |
        Sort-Object -Property @{ Expression = { $_.HasGateway }; Descending = $true },
                              @{ Expression = { $_.IsWireless }; Descending = $true } |
        Select-Object -First 1

    if ($preferred) { return $preferred.Ip }
    return "127.0.0.1"
}

function Get-MimeType([string]$Path) {
    $ext = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
    $map = @{
        ".html"  = "text/html; charset=utf-8"
        ".htm"   = "text/html; charset=utf-8"
        ".css"   = "text/css; charset=utf-8"
        ".js"    = "application/javascript; charset=utf-8"
        ".mjs"   = "application/javascript; charset=utf-8"
        ".json"  = "application/json; charset=utf-8"
        ".txt"   = "text/plain; charset=utf-8"
        ".xml"   = "application/xml; charset=utf-8"
        ".svg"   = "image/svg+xml"
        ".png"   = "image/png"
        ".jpg"   = "image/jpeg"
        ".jpeg"  = "image/jpeg"
        ".gif"   = "image/gif"
        ".webp"  = "image/webp"
        ".ico"   = "image/x-icon"
        ".pdf"   = "application/pdf"
        ".wasm"  = "application/wasm"
        ".mp3"   = "audio/mpeg"
        ".mp4"   = "video/mp4"
        ".woff"  = "font/woff"
        ".woff2" = "font/woff2"
        ".zip"   = "application/zip"
    }
    if ($map.ContainsKey($ext)) { return $map[$ext] }
    return "application/octet-stream"
}

function Send-Response {
    param(
        [System.Net.Sockets.NetworkStream]$Stream,
        [int]$StatusCode,
        [string]$StatusText,
        [string]$ContentType,
        [byte[]]$Body,
        [bool]$HeadOnly = $false
    )
    if ($null -eq $Body) { $Body = [byte[]]@() }
    $header = "HTTP/1.1 $StatusCode $StatusText`r`n" +
              "Content-Type: $ContentType`r`n" +
              "Content-Length: $($Body.Length)`r`n" +
              "Cache-Control: no-cache`r`n" +
              "Connection: close`r`n`r`n"
    $headerBytes = [System.Text.Encoding]::ASCII.GetBytes($header)
    $Stream.Write($headerBytes, 0, $headerBytes.Length)
    if (-not $HeadOnly -and $Body.Length -gt 0) {
        $Stream.Write($Body, 0, $Body.Length)
    }
    $Stream.Flush()
}

if ([string]::IsNullOrWhiteSpace($BindIp)) {
    $BindIp = Get-ConnectedIPv4
}
if ([string]::IsNullOrWhiteSpace($WebRoot)) {
    $WebRoot = Join-Path $PSScriptRoot "public"
}
$WebRoot = [System.IO.Path]::GetFullPath($WebRoot)
if (-not (Test-Path $WebRoot)) {
    New-Item -ItemType Directory -Path $WebRoot | Out-Null
}
$rootPrefix = $WebRoot.TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar

$ipAddress = [System.Net.IPAddress]::Parse($BindIp)
$listener = [System.Net.Sockets.TcpListener]::new($ipAddress, $Port)
$startedAt = [DateTime]::UtcNow

try {
    $listener.Start()
    $url = "http://${BindIp}:${Port}/"
    Write-Host "Local server running at $url" -ForegroundColor Green
    Write-Host "Serving directory: $WebRoot"
    Write-Host "Press Ctrl+C to stop."

    while ($true) {
        $client = $listener.AcceptTcpClient()
        try {
            $client.ReceiveTimeout = 5000
            $client.SendTimeout = 5000
            $remote = $client.Client.RemoteEndPoint.ToString()
            $stream = $client.GetStream()

            $reader = [System.IO.StreamReader]::new($stream, [System.Text.Encoding]::ASCII, $false, 1024, $true)
            $requestLine = $reader.ReadLine()
            if ([string]::IsNullOrEmpty($requestLine)) { continue }

            # Drain remaining request headers
            while ($true) {
                $line = $reader.ReadLine()
                if ([string]::IsNullOrEmpty($line)) { break }
            }

            $parts = $requestLine.Split(' ')
            if ($parts.Length -lt 2) {
                $body = [System.Text.Encoding]::UTF8.GetBytes("400 Bad Request")
                Send-Response -Stream $stream -StatusCode 400 -StatusText "Bad Request" -ContentType "text/plain; charset=utf-8" -Body $body
                continue
            }

            $method = $parts[0].ToUpperInvariant()
            $rawTarget = $parts[1]
            $headOnly = ($method -eq "HEAD")

            if ($method -ne "GET" -and $method -ne "HEAD") {
                $body = [System.Text.Encoding]::UTF8.GetBytes("405 Method Not Allowed")
                Send-Response -Stream $stream -StatusCode 405 -StatusText "Method Not Allowed" -ContentType "text/plain; charset=utf-8" -Body $body
                Write-Host "$(Get-Date -Format 'HH:mm:ss') $remote $method $rawTarget -> 405"
                continue
            }

            $pathOnly = ($rawTarget -split '\?', 2)[0]
            $decodedPath = [System.Uri]::UnescapeDataString($pathOnly)

            if ($decodedPath -eq "/api/status") {
                $uptimeSec = [int]([DateTime]::UtcNow - $startedAt).TotalSeconds
                $payload = @{
                    status   = "ok"
                    ip       = $BindIp
                    port     = $Port
                    url      = $url
                    hostname = $env:COMPUTERNAME
                    webRoot  = $WebRoot
                    uptime   = $uptimeSec
                    time     = (Get-Date).ToString("o")
                } | ConvertTo-Json -Compress
                $body = [System.Text.Encoding]::UTF8.GetBytes($payload)
                Send-Response -Stream $stream -StatusCode 200 -StatusText "OK" -ContentType "application/json; charset=utf-8" -Body $body -HeadOnly $headOnly
                Write-Host "$(Get-Date -Format 'HH:mm:ss') $remote $method $decodedPath -> 200"
                continue
            }

            $relPath = $decodedPath.TrimStart('/').Replace('/', [System.IO.Path]::DirectorySeparatorChar)
            $fullPath = [System.IO.Path]::GetFullPath((Join-Path $WebRoot $relPath))

            $isInsideRoot = ($fullPath.Equals($WebRoot, [System.StringComparison]::OrdinalIgnoreCase)) -or
                            ($fullPath.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase))
            if (-not $isInsideRoot) {
                $body = [System.Text.Encoding]::UTF8.GetBytes("403 Forbidden")
                Send-Response -Stream $stream -StatusCode 403 -StatusText "Forbidden" -ContentType "text/plain; charset=utf-8" -Body $body -HeadOnly $headOnly
                Write-Host "$(Get-Date -Format 'HH:mm:ss') $remote $method $decodedPath -> 403"
                continue
            }

            if (Test-Path -LiteralPath $fullPath -PathType Container) {
                $indexFile = Join-Path $fullPath "index.html"
                if (Test-Path -LiteralPath $indexFile -PathType Leaf) {
                    $fullPath = $indexFile
                } else {
                    $items = Get-ChildItem -LiteralPath $fullPath | Sort-Object -Property @{ Expression = { $_.PSIsContainer }; Descending = $true }, Name
                    $listHtml = New-Object System.Text.StringBuilder
                    [void]$listHtml.AppendLine("<!DOCTYPE html><html><head><meta charset='utf-8'><title>Index of $([System.Net.WebUtility]::HtmlEncode($decodedPath))</title>")
                    [void]$listHtml.AppendLine("<style>body{font-family:system-ui,sans-serif;max-width:720px;margin:2rem auto;padding:0 1rem;background:#0f172a;color:#e2e8f0}a{color:#38bdf8;text-decoration:none}a:hover{text-decoration:underline}li{margin:.4rem 0}</style></head><body>")
                    [void]$listHtml.AppendLine("<h1>Index of $([System.Net.WebUtility]::HtmlEncode($decodedPath))</h1><ul>")
                    if ($decodedPath -ne "/") {
                        [void]$listHtml.AppendLine("<li><a href='..'>../</a></li>")
                    }
                    foreach ($item in $items) {
                        $suffix = if ($item.PSIsContainer) { "/" } else { "" }
                        $href = [System.Uri]::EscapeDataString($item.Name) + $suffix
                        $label = [System.Net.WebUtility]::HtmlEncode($item.Name + $suffix)
                        [void]$listHtml.AppendLine("<li><a href='$href'>$label</a></li>")
                    }
                    [void]$listHtml.AppendLine("</ul></body></html>")
                    $body = [System.Text.Encoding]::UTF8.GetBytes($listHtml.ToString())
                    Send-Response -Stream $stream -StatusCode 200 -StatusText "OK" -ContentType "text/html; charset=utf-8" -Body $body -HeadOnly $headOnly
                    Write-Host "$(Get-Date -Format 'HH:mm:ss') $remote $method $decodedPath -> 200 (dir)"
                    continue
                }
            }

            if (Test-Path -LiteralPath $fullPath -PathType Leaf) {
                $body = [System.IO.File]::ReadAllBytes($fullPath)
                $mime = Get-MimeType $fullPath
                Send-Response -Stream $stream -StatusCode 200 -StatusText "OK" -ContentType $mime -Body $body -HeadOnly $headOnly
                Write-Host "$(Get-Date -Format 'HH:mm:ss') $remote $method $decodedPath -> 200"
            } else {
                $body = [System.Text.Encoding]::UTF8.GetBytes("404 Not Found: $decodedPath")
                Send-Response -Stream $stream -StatusCode 404 -StatusText "Not Found" -ContentType "text/plain; charset=utf-8" -Body $body -HeadOnly $headOnly
                Write-Host "$(Get-Date -Format 'HH:mm:ss') $remote $method $decodedPath -> 404"
            }
        } catch {
            Write-Host "$(Get-Date -Format 'HH:mm:ss') Error handling request: $($_.Exception.Message)" -ForegroundColor Yellow
        } finally {
            $client.Close()
        }
    }
} finally {
    $listener.Stop()
    Write-Host "Server stopped."
}
