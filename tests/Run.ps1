[CmdletBinding()]
param(
    [string] $Compiler = 'ISCC.exe',
    [ValidateSet('x86', 'x64')]
    [string[]] $Architecture = @('x86', 'x64')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Invoke-TestProgram {
    param([string] $Program, [string[]] $Arguments, [string] $Log)

    $argumentsWithLog = $Arguments + @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', ('/LOG="{0}"' -f $Log))
    $process = Start-Process -FilePath $Program -ArgumentList $argumentsWithLog -WindowStyle Hidden -Wait -PassThru
    if ($process.ExitCode -ne 0) {
        throw "$Program exited with code $($process.ExitCode). See $Log"
    }
}

function Invoke-TestInstall {
    param([string] $Directory, [string] $Case, [switch] $Enabled, [switch] $Retained, [string] $Task)

    $log = Join-Path $Directory "$Case.log"
    $options = @('/SP-', "/Enabled=$([int]$Enabled.IsPresent)", "/Retained=$([int]$Retained.IsPresent)")
    if ($Task) {
        $options += "/MERGETASKS=$Task"
    }

    # Setup installs its embedded copy. Hold the original open to cause a sharing violation.
    $locked = [IO.File]::Open("$Directory\source.bin", 'Open', 'Read', 'None')
    try {
        Invoke-TestProgram "$Directory\install.exe" $options $log
    }
    finally {
        $locked.Dispose()
    }

    $messages = Get-Content -LiteralPath $log -Raw
    if ($messages -notmatch 'InnoWOF test checks passed' -or $messages -match 'InnoWOF: stopped compression') {
        throw "Installer checks failed. See $log"
    }

    if ($Enabled) {
        $checks = @(
            'ignored 2 duplicate'
            'null character'
            'missing.bin (Windows error 2)'
            'source.bin (Windows error 32)'
            '2 skipped, 0 unprocessed'
        )
        foreach ($expected in $checks) {
            if (!$messages.Contains($expected)) {
                throw "Missing '$expected' in $log"
            }
        }
    }
    elseif ($messages -notmatch 'InnoWOF: compression task not selected' -or $messages -match 'null character') {
        throw "Expected compression to be disabled. See $log"
    }

    $hash = (Get-FileHash -LiteralPath "$Directory\source.bin").Hash
    foreach ($name in 'sub\payload.bin', 'renamed.bin', 'manual.bin', 'unmarked.bin') {
        if ((Get-FileHash -LiteralPath "$Directory\app\$name").Hash -ne $hash) {
            throw "File contents changed in $Case for $name"
        }
    }

    Write-Host "Passed $Case"
}

function Test-InnoWOF {
    param([string] $Arch, [bool] $OptIn)

    $id = [guid]::NewGuid().ToString('N')
    $directory = Join-Path ([IO.Path]::GetTempPath()) "InnoWOF $id"
    $null = [IO.Directory]::CreateDirectory("$directory\payload\sub")
    Write-Host "Testing $Arch (opt-in=$OptIn) in $directory"

    [IO.File]::WriteAllText("$directory\source.bin", ('InnoWOF test data ' * 16384))
    Copy-Item -LiteralPath "$directory\source.bin" -Destination "$directory\payload\sub\payload.bin"
    [IO.File]::WriteAllText("$directory\payload\empty.bin", '')
    [IO.File]::WriteAllText("$directory\payload\tiny.bin", 'tiny')

    $options = @('/Q', "/DTestId=$id", "/DTestDir=$directory", "/DTestArch=$Arch")
    if ($OptIn) {
        $options += '/DInnoWOFCompressionTask'
    }

    & $Compiler @options "$PSScriptRoot\Setup.iss"
    if ($LASTEXITCODE -ne 0) {
        throw "ISCC exited with code $LASTEXITCODE"
    }

    $uninstaller = "$directory\app\unins000.exe"
    try {
        if ($OptIn) {
            Invoke-TestInstall $directory 'fresh-unchecked'
            Invoke-TestInstall $directory 'select' -Enabled -Task 'innowofcompress'
            Invoke-TestInstall $directory 'remember-selection' -Enabled
            Invoke-TestInstall $directory 'deselect' -Retained -Task '!innowofcompress'
            Invoke-TestInstall $directory 'remember-deselection' -Retained
        }
        else {
            Invoke-TestInstall $directory 'default' -Enabled
            Invoke-TestInstall $directory 'already-compressed' -Enabled
        }

        if (!(Test-Path -LiteralPath $uninstaller)) {
            throw "Missing uninstaller in $directory"
        }
    }
    finally {
        if (Test-Path -LiteralPath $uninstaller) {
            Invoke-TestProgram $uninstaller @() "$directory\uninstall.log"
        }
    }

    if (Test-Path -LiteralPath "$directory\app") {
        throw "Uninstall left files in $directory\app"
    }

    Write-Host 'Passed uninstall'

    $root = Get-Item -LiteralPath $directory
    if ($root.Parent.FullName -eq (Get-Item -LiteralPath ([IO.Path]::GetTempPath())).FullName -and
        $root.Name -eq "InnoWOF $id" -and !($root.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Remove-Item -LiteralPath $root.FullName -Recurse -Force
    }
}

foreach ($arch in $Architecture) {
    Test-InnoWOF $arch $false
    Test-InnoWOF $arch $true
}
