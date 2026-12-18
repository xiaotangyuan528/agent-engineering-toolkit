#Requires -Version 7.2
# Exercise only the source selectors. Never execute the installer, Codex or the scheduler.
$ErrorActionPreference = 'Stop'
$file = Join-Path $PSScriptRoot 'install-usage-reporter.ps1'
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw 'Installer does not parse' }
foreach ($name in 'Get-ReporterRepository','Test-ReporterGitSource','Assert-MeterSource') {
    $defs = @($ast.FindAll({param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -ceq $name}, $true))
    if ($defs.Count -ne 1) { throw "Expected exactly one $name" }
    . ([scriptblock]::Create($defs[0].Extent.Text))
}
$new = 'zhisuan-sanbu/agent-engineering-toolkit'
$old = 'xiaotangyuan528/agent-engineering-toolkit'
if ((Get-ReporterRepository) -cne $new -or (Get-ReporterRepository -Previous) -cne $old) { throw 'Wrong default or migration source' }
foreach ($slug in $new,$old) {
    foreach ($source in $slug,"https://github.com/$slug","https://github.com/$slug.git") {
        $info = @{marketplaceSource=@{sourceType='git';source=$source}}
        if (!(Test-ReporterGitSource $info.marketplaceSource)) { throw "Unexpected rejection of $source" }
        Assert-MeterSource $info
    }
}
foreach ($source in 'another/agent-engineering-toolkit',"$new-extra","http://github.com/$new","https://github.com/$new.git?ref=other","https://github.com.example.invalid/$new","https://github.com/$old.git/other") {
    $info = @{marketplaceSource=@{sourceType='git';source=$source}}
    if (Test-ReporterGitSource $info.marketplaceSource) { throw 'Unapproved Git origin' }
    $rejected = $false
    try { Assert-MeterSource $info } catch { if ($_.Exception.Message -notlike 'Unexpected marketplace source*') { throw }; $rejected = $true }
    if (!$rejected) { throw 'Source assertion skipped' }
}
if (Test-ReporterGitSource @{sourceType='local';source=$new}) { throw 'A local catalog must use the separate path check' }
Write-Output 'PASS organization and former catalog URLs, default and transition selection, foreign sources refused'
