BeforeAll {
  Import-Module "$PSScriptRoot/../CrossroadsClient/CrossroadsClient.psd1" -Force
  $source = @{
    BaseUrl = 'https://example.invalid/api'
    ClientId = 'client'
    ClientSecret = 'secret'
    Tenant = 'receiver'
    Partner = 'sender'
    EffectiveAsOf = [datetime]'2026-06-02'
  }
}

Describe 'incoming supply' {
  BeforeEach {
    Mock Invoke-RestMethod -ModuleName CrossroadsClient { @{ access_token = 'test' } }
    # Synthetic example of the documented array, passed through the real JSON decoder.
    $plan = @{
      id = 'a'
      routing = @{ origin_tenant_name = 'sender'; destination_tenant_name = 'receiver' }
      effective_from = '2026-06-02T00:00:00Z'
      effective_to = '2026-06-02T00:00:00Z'
      status = 'synced'
      tank_ids = @('2','1')
      destination_supply_plan = @{
        site = @{ source_id = '001'; source_name = 'Depot' }
        product = @{ source_id = 'P' }
        rank = 0
        components = @(
          @{ product = @{ source_name = 'A' }; supplier = @{ source_id = 'S' }
             terminal = @{ source_name = 'T' }; price_type = 'rack' }
        )
      }
    }
    Mock Invoke-WebRequest -ModuleName CrossroadsClient {
      @{ StatusCode = 200; Content = ConvertTo-Json -InputObject @($plan) -Depth 10 }
    }
  }
  It 'requests the calendar day and maps each component, including optional keys' {
    $second = $plan.destination_supply_plan.components[0].Clone()
    $second.load_number = '002'
    $plan.destination_supply_plan.components += $second
    $rows = Get-CrossroadsSupplyPlan @source | ConvertTo-CrossroadsSupplyRow
    $rows.Count | Should -Be 2
    $rows[0].'Tank Id' | Should -Be '1, 2'
    $rows[0].'Site Number' | Should -BeExactly '001'
    $rows[0].'Tank Product' | Should -Be 'P'
    $rows[0].'Load Number' | Should -BeNullOrEmpty
    $rows[1].'Load Number' | Should -BeExactly '002'
    $rows[0].'Effective From' | Should -Be '2026-06-02'
    Should -Invoke Invoke-WebRequest -ModuleName CrossroadsClient -Times 1 -Exactly -ParameterFilter {
      $Uri -eq 'https://example.invalid/api/v1/supply_plan/get_all?limit=100&skip=0' -and
      ($Body | ConvertFrom-Json).effective_as_of -eq '2026-06-02' -and
      ($Body | ConvertFrom-Json).partner_tenant -eq 'sender' -and $Headers['X-Tenant-Name'] -eq 'receiver'
    }
  }
  It 'handles an empty result' {
    Mock Invoke-WebRequest -ModuleName CrossroadsClient { @{ StatusCode = 200; Content = '[]' } }
    @(Get-CrossroadsSupplyPlan @source).Count | Should -Be 0
  }
  It 'excludes previous and future plans' {
    $plan.effective_to = '2026-06-01'
    @(Get-CrossroadsSupplyPlan @source).Count | Should -Be 0
    $plan.effective_from = $plan.effective_to = '2026-06-03'
    @(Get-CrossroadsSupplyPlan @source).Count | Should -Be 0
  }
  It 'refuses the wrong route' {
    $plan.routing.destination_tenant_name = 'other'
    { Get-CrossroadsSupplyPlan @source } | Should -Throw '*route*'
  }
  It 'keeps unmapped records available for inspection, not export' {
    $plan.destination_supply_plan = $null
    $plan.status = 'origin_mapped'
    $raw = Get-CrossroadsSupplyPlan @source
    $raw.status | Should -Be 'origin_mapped'
    { $raw | ConvertTo-CrossroadsSupplyRow } | Should -Throw '*Incomplete*'
  }
  Context 'more than one page' {
    BeforeEach {
      $page = foreach ($i in 1..100) { $item = $plan.Clone(); $item.id = "p$i"; $item }
      $json = ConvertTo-Json -InputObject $page -Depth 10 -Compress
      Mock Invoke-WebRequest -ModuleName CrossroadsClient { @{ StatusCode = 200; Content = $json } } -ParameterFilter { $Uri -like '*skip=0' }
    }
    It 'uses one token for both pages' {
      @(Get-CrossroadsSupplyPlan @source).Count | Should -Be 101
      Should -Invoke Invoke-RestMethod -ModuleName CrossroadsClient -Times 1 -Exactly
      Should -Invoke Invoke-WebRequest -ModuleName CrossroadsClient -Times 1 -Exactly -ParameterFilter { $Uri -like '*skip=100' }
    }
    It 'accepts a final empty array after a full page' {
      Mock Invoke-WebRequest -ModuleName CrossroadsClient { @{ StatusCode = 200; Content = '[]' } } -ParameterFilter { $Uri -like '*skip=100' }
      @(Get-CrossroadsSupplyPlan @source).Count | Should -Be 100
    }
    It 'emits nothing for a 200 final page with <Kind>' -ForEach @(
      @{ Kind = 'JSON null'; Payload = 'null' }
      @{ Kind = 'zero bytes'; Payload = '' }
      @{ Kind = 'a bare object'; Payload = '{}' }
    ) {
      Mock Invoke-WebRequest -ModuleName CrossroadsClient { @{ StatusCode = 200; Content = $Payload } } -ParameterFilter { $Uri -like '*skip=100' }
      $seen = [Collections.Generic.List[object]]::new()
      { Get-CrossroadsSupplyPlan @source | ForEach-Object { $seen.Add($_) } } | Should -Throw '*array*skip=100*'
      $seen.Count | Should -Be 0
    }
    It 'stops a repeated page' {
      Mock Invoke-WebRequest -ModuleName CrossroadsClient { @{ StatusCode = 200; Content = $json } } -ParameterFilter { $Uri -like '*skip=100' }
      { Get-CrossroadsSupplyPlan @source } | Should -Throw '*repeated*'
    }
    It 'emits nothing on a later HTTP error' {
      Mock Invoke-WebRequest -ModuleName CrossroadsClient { @{ StatusCode = 503; Content = 'unavailable' } } -ParameterFilter { $Uri -like '*skip=100' }
      $seen = [Collections.Generic.List[object]]::new()
      { Get-CrossroadsSupplyPlan @source | ForEach-Object { $seen.Add($_) } } | Should -Throw '*503*'
      $seen.Count | Should -Be 0
    }
  }
}
