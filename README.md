# local-server

Zero-dependency Windows local HTTP server built with PowerShell (`System.Net.Sockets.TcpListener`). It automatically binds to your active Wi-Fi/LAN IPv4 address without requiring Python, Node.js, or administrator privileges.

## Features

- Auto-detects the connected IPv4 address (preferring active Wi-Fi/LAN adapters with a default gateway)
- Serves static files from `public/` with common MIME types and directory listings
- Built-in `/api/status` JSON health endpoint
- Root-boundary protection against directory traversal
- One-click launcher via `start.bat`

## Usage

Double-click `start.bat`, or run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\server.ps1
```

Optional parameters:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\server.ps1 -Port 3000 -BindIp 0.0.0.0 -WebRoot .\public
```

Then open `http://<your-ip>:8080/` from any device on the same network.

## Files

- `server.ps1` — PowerShell HTTP server
- `public/index.html` — Default status page
- `start.bat` — Windows batch launcher

## Firewall (Optional)

If another device on your LAN cannot reach the server, allow inbound traffic on the chosen port from an Administrator PowerShell window:

```powershell
New-NetFirewallRule -DisplayName "Local Server 8080" -Direction Inbound -Protocol TCP -LocalPort 8080 -Action Allow -Profile Private
```
