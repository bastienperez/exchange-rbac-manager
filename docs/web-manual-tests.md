# Web UI: tests

## Automated

Run from the repository root.

```powershell
# Pester 5: server security, route table, demo data, entry point, live HTTP
Invoke-Pester ./Tests
```

```bash
# Playwright walk of the 11 views in demo mode, light theme screenshots, console error check
node Tests/Web/demo-walk.mjs ./Tests/Web/screenshots
```

The walk needs pwsh 7.2 or later and the `playwright` package. Set `PLAYWRIGHT_PATH` to the package folder if it is not installed next to the script. Set `PLAYWRIGHT_CHROMIUM` to a Chromium binary if the cached browser has another version than the package expects.

## Manual: Windows hardened workstation

Use a standard user account (not a local admin) on a machine with the EDR and AppLocker policies of production.

1. `pwsh` (7.2 or later), then `Import-Module ExchangeRBACManager`.
2. `Invoke-ExchangeRBACManager -Demo`. The browser opens on `http://127.0.0.1:<port>/`. Check that the address bar shows no `?code=` after load.
3. If the console shows `Access denied` on start, note the exact message. The server then tries `http://localhost:<port>/`. Check the page still loads.
4. Note any EDR alert about `pwsh.exe` listening on a port. The listener is bound to the loopback only.
5. With AppLocker in Constrained Language Mode, `Add-Type` and .NET calls are blocked. Note whether the server starts at all.
6. Close the demo with Quit. Then `Invoke-ExchangeRBACManager -Web` and connect with WAM off, then with WAM on.
7. Open each view, run one dry-run preview (Edit on a custom role, then Cancel).
8. `Invoke-ExchangeRBACManager` with no switch must still open the WPF window, also on Windows PowerShell 5.1.
9. From another machine on the network, `http://<this machine>:<port>/` must not answer.
10. Ctrl+C in the console stops the server and disconnects Exchange Online (`Get-ConnectionInformation` is empty afterwards).

## Manual: macOS

1. `pwsh`, then `Import-Module ExchangeRBACManager`.
2. `Invoke-ExchangeRBACManager` with no switch opens the web UI.
3. Connect. The Microsoft sign-in opens in the browser. If it does not finish, tick "Device code sign-in", connect again, and follow the code shown in the console.
4. Reload the tab. The page asks for a new session. Press L in the console. A new tab opens and works.
5. Export CSV, PNG and HTML from the Visualizer. The files land in the Downloads folder.
6. `Invoke-ExchangeRBACRelationship` writes its HTML file to the temp folder (it used `$env:TEMP`, which is empty on macOS).

## Security checks to repeat after a change

- `curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:<port>/api/ping` gives 401.
- A request with `Host: evil.example` is refused.
- `/../ExchangeRBACManager.psd1`, `/%2e%2e/...` and `/.git/config` give 404.
- A second POST to `/api/session` gives 401 and a console warning.
- The console log lines never show a code or a token.

Residual risk, accepted for a tool bound to 127.0.0.1: a local process of another user that reads the launch code from the process list within 60 seconds and loads the page before the browser does wins the race. The real page then fails its exchange and the console warns on that second exchange.
