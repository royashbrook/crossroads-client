# CrossroadsClient

Unofficial PowerShell client for the [Gravitate Crossroads Integration API](https://docs.gravitate.energy/docs/crossroads-api/index.html).

## Scope

The module handles Crossroads authentication and POST requests. It does not contain customer mappings, credentials, tenant values, lifecycle rules, or send-state caching.

## Usage

`Send-CrossroadsBolImage` accepts `BaseUrl`, `Token`, `Tenant`, `DestinationTenant`,
`OrderNumber`, `BolNumber`, `FileName`, PDF `Bytes`, and explicit `-AllowWrite`.
It sends one multipart POST to `/v1/order/save_bol_image`, without redirects or
automatic retries. Transport errors propagate; HTTP responses retain `http`,
`data`, and `parse_error`. HTTP acceptance is not image-readback confirmation.
Source retrieval, receipts and replay policy belong to the integration, not this
client. Do not log tokens or arbitrary response bodies.

For JSON calls, `Invoke-CrossroadsRequest -ThrowOnTransportError` preserves the
original transport exception. Omitting it preserves the existing `http = 0` result
contract for callers that process failures as result rows.

`Invoke-CrossroadsRequest -OriginInstance 'source-system'` sends the optional
`X-Origin-Instance-Name` header when the source tenant needs explicit instance
selection. Omission leaves the header absent; explicitly blank values fail before
HTTP. This is separate from the source and destination tenant names.

```powershell
Install-Module CrossroadsClient
Import-Module CrossroadsClient

$token = Get-CrossroadsToken `
  -BaseUrl $env:CROSSROADS_BASE_URL `
  -TokenPath '/auth/token' `
  -ClientId $env:CROSSROADS_CLIENT_ID `
  -ClientSecret $env:CROSSROADS_CLIENT_SECRET `
  -GrantType 'password'

Invoke-CrossroadsRequest `
  -BaseUrl $env:CROSSROADS_BASE_URL `
  -Path '/v1/order/get' `
  -Body @{ order_number = '123' } `
  -Token $token `
  -Tenant 'tenant-a' `
  -DestinationTenant 'tenant-b' `
  -ReadOnly
```

Crossroads uses POST routes for both reads and writes. Pass `-ReadOnly` or `-AllowWrite` explicitly. Treat returned access tokens as bearer secrets and do not log them.

For a prepared JSON string, pass `-Body $json -RawJson`. The client validates JSON syntax and sends the original text as UTF-8 bytes without formatting or double encoding. Object bodies keep their existing serialization behavior.

Responses retain the actual HTTP status in `http`. JSON bodies are decoded into `data`; an empty body becomes null. A nonempty body that is not valid JSON is retained unchanged in `data` with `parse_error` populated. Check that field before treating a response as application success. Transport failures return `http = 0`. Token failures throw.

## Incoming supply plans

[Get Supply Plans](https://docs.gravitate.energy/docs/crossroads-api/get-supply-plans-v-1-supply-plan-get-all-post) reads both directions.
This command expects incoming plans only and refuses an unexpected route.
Choose the calendar date in the business time zone. Both effective dates are inclusive.

```powershell
$source = @{
  BaseUrl = $env:CROSSROADS_BASE_URL
  ClientId = $env:CROSSROADS_CLIENT_ID
  ClientSecret = $env:CROSSROADS_CLIENT_SECRET
  Tenant = 'receiving-tenant'
  Partner = 'sending-tenant'
}
$plans = @(Get-CrossroadsSupplyPlan @source -EffectiveAsOf (Get-Date))
$rows = $plans | ConvertTo-CrossroadsSupplyRow
```

The read authenticates once and returns the original plans after all pages succeed.
It uses `Invoke-CrossroadsRequest -NoEnumerate` to preserve response arrays.
An empty array ends the read. An empty body, JSON null or an object fails it.
The optional conversion uses the destination copy, keeps tanks together and emits
one row per component. Unmapped plans stop conversion. Collect the rows before
delivery. Values are data, not escaped for spreadsheet formulas.

## Testing

```powershell
Invoke-Pester ./tests
Test-ModuleManifest ./CrossroadsClient/CrossroadsClient.psd1
```

## Versioning

Tags select the major and minor version (`v1.2`). The patch version is the number of commits since that tag. Commits to `main` publish after CI; an existing gallery version is skipped.
