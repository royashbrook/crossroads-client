Set-StrictMode -Version Latest

function Get-CrossroadsToken {
  <#
  .SYNOPSIS
  Requests a bearer token from a Crossroads authentication endpoint.

  .DESCRIPTION
  Sends either explicit client credential fields or a caller-supplied form body. The returned
  token is a bearer secret. Do not write it to transcripts, logs, or verbose output.

  .EXAMPLE
  $token = Get-CrossroadsToken -BaseUrl 'https://crossroads.example/api' `
    -TokenPath '/auth/token' -ClientId $clientId -ClientSecret $clientSecret `
    -GrantType 'password'
  #>
  [CmdletBinding(DefaultParameterSetName = 'Credentials')]
  param(
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string]$BaseUrl,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string]$TokenPath,
    [Parameter(Mandatory, ParameterSetName = 'Credentials')] [string]$ClientId,
    [Parameter(Mandatory, ParameterSetName = 'Credentials')] [string]$ClientSecret,
    [Parameter(Mandatory, ParameterSetName = 'Credentials')] [string]$GrantType,
    [Parameter(Mandatory, ParameterSetName = 'Body')] [hashtable]$TokenBody,
    [ValidateRange(1, 3600)] [int]$TimeoutSec = 60
  )

  $body = if ($PSCmdlet.ParameterSetName -eq 'Body') {
    $TokenBody
  }
  else {
    @{
      grant_type = $GrantType
      client_id = $ClientId
      client_secret = $ClientSecret
    }
  }
  $response = Invoke-RestMethod -Method Post `
    -Uri ($BaseUrl.TrimEnd('/') + '/' + $TokenPath.TrimStart('/')) `
    -ContentType 'application/x-www-form-urlencoded' -Body $body -TimeoutSec $TimeoutSec -ErrorAction Stop
  if ([string]::IsNullOrWhiteSpace($response.access_token)) {
    throw 'Crossroads token response was empty.'
  }
  $response.access_token
}

function Invoke-CrossroadsRequest {
  <#
  .SYNOPSIS
  Sends a POST request to the Crossroads Integration API.

  .DESCRIPTION
  Crossroads uses POST routes for both reads and writes. Callers must declare read-only or write
  intent explicitly. HTTP responses are normalized to an object with http and data properties.
  With RawJson, Body must be valid JSON text and is sent unchanged as UTF-8 bytes.
  With NoEnumerate, keep top-level response arrays intact, including [] and [one].

  .EXAMPLE
  Invoke-CrossroadsRequest -BaseUrl 'https://crossroads.example/api' `
    -Path '/v1/order/get' -Body @{ order_number = '123' } -Token $token `
    -Tenant 'tenant-a' -DestinationTenant 'tenant-b' -ReadOnly
  #>
  [CmdletBinding(DefaultParameterSetName = 'Read')]
  param(
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string]$BaseUrl,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string]$Path,
    [Parameter(Mandatory)] [object]$Body,
    [switch]$RawJson,
    [switch]$ThrowOnTransportError,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string]$Token,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string]$Tenant,
    [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string]$DestinationTenant,
    [Parameter(Mandatory, ParameterSetName = 'Read')] [switch]$ReadOnly,
    [Parameter(Mandatory, ParameterSetName = 'Write')] [switch]$AllowWrite,
    [ValidateRange(1, 3600)] [int]$TimeoutSec = 60,
    [ValidateNotNullOrEmpty()] [ValidatePattern('\S')] [string]$OriginInstance,
    [switch]$NoEnumerate
  )

  $headers = @{
    Authorization = "Bearer $Token"
    Accept = 'application/json'
    'X-Tenant-Name' = $Tenant
    'X-Dest-Tenant-Name' = $DestinationTenant
  }
  if ($OriginInstance) { $headers['X-Origin-Instance-Name'] = $OriginInstance }
  $json = if ($RawJson) {
    if ($Body -isnot [string] -or -not (Test-Json -Json $Body -ErrorAction Stop)) {
      throw 'RawJson requires valid JSON text.'
    }
    ,[Text.Encoding]::UTF8.GetBytes($Body)
  }
  else { ConvertTo-Json -InputObject $Body -Depth 12 -Compress }
  try {
    $response = Invoke-WebRequest -Method Post `
      -Uri ($BaseUrl.TrimEnd('/') + '/' + $Path.TrimStart('/')) `
      -Headers $headers -ContentType 'application/json' -Body $json -TimeoutSec $TimeoutSec -SkipHttpErrorCheck -ErrorAction Stop
  }
  catch {
    if ($ThrowOnTransportError) { throw }
    return [pscustomobject]@{ http = 0; data = $_.Exception.Message }
  }

  $data = $null
  $parseError = $null
  if ($response.Content) {
    try { $data = ConvertFrom-Json -InputObject $response.Content -NoEnumerate:$NoEnumerate -ErrorAction Stop }
    catch { $data = $response.Content; $parseError = $_.Exception.Message }
  }
  [pscustomobject]@{ http = [int]$response.StatusCode; data = $data; parse_error = $parseError }
}

function Send-CrossroadsMultipart {
  param([Net.Http.HttpClient]$Client, [uri]$Uri, [Net.Http.MultipartFormDataContent]$Form)
  $Client.PostAsync($Uri, $Form).GetAwaiter().GetResult()
}

function Send-CrossroadsBolImage {
  <#
  .SYNOPSIS
  Uploads a BOL PDF once. Source retrieval and delivery policy belong to the caller.
  .DESCRIPTION
  No redirects or retries. Transport exceptions propagate unchanged. A returned application
  status is not evidence of destination recovery or visible image metadata.
  #>
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidatePattern('\S')][string]$BaseUrl,
    [Parameter(Mandatory)][ValidatePattern('\S')][string]$Token,
    [Parameter(Mandatory)][ValidatePattern('\S')][string]$Tenant,
    [Parameter(Mandatory)][ValidatePattern('\S')][string]$DestinationTenant,
    [Parameter(Mandatory)][ValidatePattern('\S')][string]$OrderNumber,
    [Parameter(Mandatory)][ValidatePattern('\S')][string]$BolNumber,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]*\.pdf$')][string]$FileName,
    [Parameter(Mandatory)][byte[]]$Bytes,
    [Parameter(Mandatory)][switch]$AllowWrite,
    [ValidateRange(1, 3600)][int]$TimeoutSec = 30
  )
  if (-not $AllowWrite) { throw 'AllowWrite is required for an image upload.' }
  if ($Bytes.Length -lt 5 -or [Text.Encoding]::ASCII.GetString($Bytes, 0, 5) -cne '%PDF-') {
    throw 'Only PDF bytes may be uploaded.'
  }
  $handler = [Net.Http.HttpClientHandler]::new()
  $handler.AllowAutoRedirect = $false
  $client = [Net.Http.HttpClient]::new($handler)
  $form = [Net.Http.MultipartFormDataContent]::new()
  try {
    $client.Timeout = [timespan]::FromSeconds($TimeoutSec)
    $client.DefaultRequestHeaders.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $Token)
    $client.DefaultRequestHeaders.Add('X-Tenant-Name', $Tenant)
    $client.DefaultRequestHeaders.Add('X-Dest-Tenant-Name', $DestinationTenant)
    $form.Add([Net.Http.StringContent]::new($OrderNumber), 'order_number')
    $form.Add([Net.Http.StringContent]::new($BolNumber), 'bol_number')
    $file = [Net.Http.ByteArrayContent]::new($Bytes)
    $file.Headers.ContentType = [Net.Http.Headers.MediaTypeHeaderValue]::new('application/pdf')
    $form.Add($file, 'file', $FileName)
    $response = Send-CrossroadsMultipart $client ($BaseUrl.TrimEnd('/') + '/v1/order/save_bol_image') $form
    try {
      $content = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
      $data = $null
      $parseError = $null
      if ($content) {
        try { $data = $content | ConvertFrom-Json -ErrorAction Stop }
        catch { $data = $content; $parseError = $_.Exception.Message }
      }
      [pscustomobject]@{ http = [int]$response.StatusCode; data = $data; parse_error = $parseError }
    } finally { $response.Dispose() }
  } finally { $form.Dispose(); $client.Dispose() }
}

function Get-CrossroadsSupplyPlan {
  <#
  .SYNOPSIS
  Reads all pages of incoming supply plans for one partner and calendar day.
  #>
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$BaseUrl,
    [Parameter(Mandatory)][string]$Tenant,
    [Parameter(Mandatory)][string]$Partner,
    [Parameter(Mandatory)][string]$ClientId,
    [Parameter(Mandatory)][string]$ClientSecret,
    [Parameter(Mandatory)][datetime]$EffectiveAsOf
  )
  $day = $EffectiveAsOf.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture)
  $token = Get-CrossroadsToken -BaseUrl $BaseUrl -TokenPath '/auth/token' `
    -GrantType password -ClientId $ClientId -ClientSecret $ClientSecret
  $filter = @{ partner_tenant = $Partner; effective_as_of = $day }
  $seen = @{}
  # Buffer before emitting: a failed later page must not look like a complete plan.
  $plans = for ($skip = 0; ; $skip += 100) {
    $response = Invoke-CrossroadsRequest -BaseUrl $BaseUrl -Tenant $Tenant `
      -DestinationTenant $Partner -Token $token -ReadOnly -ThrowOnTransportError -NoEnumerate `
      -Path "/v1/supply_plan/get_all?limit=100&skip=$skip" -Body $filter
    if ($response.http -ne 200 -or $response.parse_error) {
      throw "Supply plan read failed (HTTP $($response.http), skip=$skip)."
    }
    $page = $response.data
    if ($page -isnot [array]) { throw "Expected a supply plan array (skip=$skip)." }
    foreach ($plan in $page) {
      if (!$plan.id -or $seen[$plan.id]) { throw "Missing or repeated supply plan id at skip=$skip." }
      $seen[$plan.id] = $true
      if ($plan.routing.origin_tenant_name -ne $Partner -or $plan.routing.destination_tenant_name -ne $Tenant) {
        throw 'Unexpected supply plan route. Expected partner to tenant.'
      }
      if ($day -ge (Get-SupplyDay $plan.effective_from) -and $day -le (Get-SupplyDay $plan.effective_to)) {
        $plan
      }
    }
    if ($page.Count -lt 100) { break }
  }
  $plans
}

function Get-SupplyDay([Parameter(Mandatory)][datetimeoffset]$Value) {
  $Value.UtcDateTime.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture)
}

function Get-SupplyLabel($Key) {
  if ($Key.PSObject.Properties['source_name']?.Value) { return $Key.source_name }
  if ($Key.PSObject.Properties['source_id']?.Value) { return $Key.source_id }
  throw 'Missing mapped name and id.'
}

function ConvertTo-CrossroadsSupplyRow {
  <#
  .SYNOPSIS
  Projects the receiving tenant's mapped plan into one row per supply component.
  #>
  [CmdletBinding()]
  param([Parameter(Mandatory, ValueFromPipeline)]$Plan)
  process {
    $copy = $Plan.destination_supply_plan
    if ($Plan.status -notin 'synced','destination_mapped' -or !$copy -or !$copy.site.source_id -or
        !$copy.components -or $null -eq $copy.rank) {
      throw 'Incomplete destination supply plan.'
    }
    foreach ($part in $copy.components) {
      [pscustomobject]@{
        'Site Number' = $copy.site.source_id
        'Site Name' = Get-SupplyLabel $copy.site
        'Tank Id' = ($Plan.tank_ids | Sort-Object) -join ', '
        'Tank Product' = Get-SupplyLabel $copy.product
        'Component Product' = Get-SupplyLabel $part.product
        'Rank' = $copy.rank
        'Terminal' = Get-SupplyLabel $part.terminal
        'Supplier' = Get-SupplyLabel $part.supplier
        'Price Type' = $part.price_type
        'Contract Number' = $part.PSObject.Properties['contract']?.Value
        'Load Number' = $part.PSObject.Properties['load_number']?.Value
        'Effective From' = Get-SupplyDay $Plan.effective_from
        'Effective To' = Get-SupplyDay $Plan.effective_to
      }
    }
  }
}

Export-ModuleMember -Function Get-CrossroadsToken, Invoke-CrossroadsRequest, Send-CrossroadsBolImage, Get-CrossroadsSupplyPlan, ConvertTo-CrossroadsSupplyRow
