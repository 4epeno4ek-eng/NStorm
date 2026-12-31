<#
  Сборка APK NETSTORM: Осколки небес для Android (без Gradle: aapt2 + javac + d8).

    powershell -ExecutionPolicy Bypass -File tools\build-android.ps1
    powershell -ExecutionPolicy Bypass -File tools\build-android.ps1 -Out "D:\куда\netstorm.apk"

  Игра netstorm.html кладётся в assets/index.html WebView-оболочки.
  Нужны JDK 17 и Android SDK 34; скрипт ищет их в %LOCALAPPDATA%\ProfWebAndroid.
#>

[CmdletBinding()]
param(
  [string]$Out = '',
  [string]$SdkRoot = '',
  [string]$JavaHome = ''
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
if (-not $Out) { $Out = Join-Path $root 'netstorm-android.apk' }
$Out = [System.IO.Path]::GetFullPath($Out)
$work = Join-Path $root 'android\build'

function Test-Jdk([string]$dir) {
  if (-not $dir) { return $false }
  return (Test-Path -LiteralPath (Join-Path $dir 'bin\javac.exe')) -and
    (Test-Path -LiteralPath (Join-Path $dir 'bin\keytool.exe'))
}

function Find-Jdk {
  $candidates = New-Object System.Collections.Generic.List[string]
  foreach ($v in @($JavaHome, $env:JAVA_HOME)) { if ($v) { $candidates.Add($v) } }
  $cache = Join-Path $env:LOCALAPPDATA 'ProfWebAndroid\jdk'
  if (Test-Path -LiteralPath $cache) {
    Get-ChildItem -LiteralPath $cache -Directory | ForEach-Object { $candidates.Add($_.FullName) }
  }
  $java = Get-Command java -ErrorAction SilentlyContinue
  if ($java -and $java.Source) { $candidates.Add((Split-Path -Parent (Split-Path -Parent $java.Source))) }
  foreach ($c in $candidates) { if (Test-Jdk $c) { return $c } }
  throw 'JDK 17 не найден (нужен для сборки APK).'
}

function Find-Sdk {
  $candidates = New-Object System.Collections.Generic.List[string]
  foreach ($v in @($SdkRoot, $env:ANDROID_HOME, $env:ANDROID_SDK_ROOT,
      (Join-Path $env:LOCALAPPDATA 'Android\Sdk'),
      (Join-Path $env:LOCALAPPDATA 'ProfWebAndroid\sdk'))) {
    if ($v) { $candidates.Add($v) }
  }
  foreach ($c in $candidates) {
    if ((Test-Path -LiteralPath (Join-Path $c 'platforms\android-34\android.jar')) -and
        (Test-Path -LiteralPath (Join-Path $c 'build-tools\34.0.0\aapt2.exe'))) {
      return $c
    }
  }
  throw 'Android SDK 34 не найден (нужны platforms;android-34 и build-tools;34.0.0).'
}

function Run([string]$file, [string[]]$arguments) {
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $code = 0
  try {
    & $file @arguments 2>&1 | ForEach-Object { Write-Host $_ }
    $code = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $old
  }
  if ($code -ne 0) { throw "Команда завершилась с кодом ${code}: $file" }
}

$jdk = Find-Jdk
$env:JAVA_HOME = $jdk
$env:Path = "$jdk\bin;$env:Path"
$sdk = Find-Sdk
$buildTools = Join-Path $sdk 'build-tools\34.0.0'
$aapt2 = Join-Path $buildTools 'aapt2.exe'
$zipalign = Join-Path $buildTools 'zipalign.exe'
$apksigner = Join-Path $buildTools 'apksigner.bat'
$d8 = Join-Path $buildTools 'd8.bat'
$androidJar = Join-Path $sdk 'platforms\android-34\android.jar'
$javac = Join-Path $jdk 'bin\javac.exe'
$keytool = Join-Path $jdk 'bin\keytool.exe'

$html = Join-Path $root 'netstorm.html'
if (-not (Test-Path -LiteralPath $html)) { throw "не найден $html" }

Write-Host '1/5. Подготовка файлов приложения…'
if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
foreach ($d in @('assets', 'gen', 'classes', 'dex')) {
  New-Item -ItemType Directory -Path (Join-Path $work $d) -Force | Out-Null
}
Copy-Item -LiteralPath $html -Destination (Join-Path $work 'assets\index.html') -Force

Write-Host '2/5. Ресурсы и манифест (aapt2)…'
Run $aapt2 @('compile', '--dir', (Join-Path $root 'android\res'), '-o', (Join-Path $work 'res.zip'))
Run $aapt2 @(
  'link',
  '-o', (Join-Path $work 'base.apk'),
  '-I', $androidJar,
  '--manifest', (Join-Path $root 'android\AndroidManifest.xml'),
  '-R', (Join-Path $work 'res.zip'),
  '-A', (Join-Path $work 'assets'),
  '--java', (Join-Path $work 'gen'),
  '--auto-add-overlay',
  '--min-sdk-version', '24',
  '--target-sdk-version', '34',
  '--version-code', '1',
  '--version-name', '1.0'
)

Write-Host '3/5. Java и DEX (javac + d8)…'
$javaSrc = Join-Path $root 'android\src\ru\netstorm\app\MainActivity.java'
$rJava = Join-Path $work 'gen\ru\netstorm\app\R.java'
Run $javac @(
  '-source', '8', '-target', '8', '-encoding', 'UTF-8', '-Xlint:-options',
  '-classpath', $androidJar,
  '-d', (Join-Path $work 'classes'),
  $javaSrc, $rJava
)
$classFiles = @(Get-ChildItem -LiteralPath (Join-Path $work 'classes') -Recurse -Filter *.class |
  ForEach-Object { $_.FullName })
if (-not $classFiles.Count) { throw 'javac не создал .class' }
$d8Args = @('--lib', $androidJar, '--min-api', '24', '--output', (Join-Path $work 'dex')) + $classFiles
Run $d8 $d8Args

Write-Host '4/5. Сборка APK и подпись…'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$apk = Join-Path $work 'base.apk'
$zip = [System.IO.Compression.ZipFile]::Open($apk, 'Update')
try {
  $old = $zip.GetEntry('classes.dex')
  if ($old) { $old.Delete() }
  [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
    $zip, (Join-Path $work 'dex\classes.dex'), 'classes.dex',
    [System.IO.Compression.CompressionLevel]::Optimal) | Out-Null
} finally {
  $zip.Dispose()
}

$aligned = Join-Path $work 'aligned.apk'
if (Test-Path -LiteralPath $aligned) { Remove-Item -LiteralPath $aligned -Force }
Run $zipalign @('-f', '4', $apk, $aligned)

$ksDir = Join-Path $env:LOCALAPPDATA 'ProfWebAndroid'
$ks = Join-Path $ksDir 'debug.keystore'
if (-not (Test-Path -LiteralPath $ks)) {
  New-Item -ItemType Directory -Path $ksDir -Force | Out-Null
  Write-Host '  создаётся отладочный ключ подписи…'
  Run $keytool @(
    '-genkeypair', '-v', '-keystore', $ks,
    '-storepass', 'android', '-keypass', 'android',
    '-alias', 'androiddebugkey', '-keyalg', 'RSA', '-keysize', '2048',
    '-validity', '10000', '-dname', 'CN=Android Debug,O=Android,C=US'
  )
}

$outDir = Split-Path -Parent $Out
if ($outDir -and -not (Test-Path -LiteralPath $outDir)) {
  New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}
if (Test-Path -LiteralPath $Out) { Remove-Item -LiteralPath $Out -Force }
Run $apksigner @(
  'sign', '--ks', $ks,
  '--ks-pass', 'pass:android', '--key-pass', 'pass:android',
  '--ks-key-alias', 'androiddebugkey',
  '--out', $Out, $aligned
)

Write-Host '5/5. Проверка подписи…'
Run $apksigner @('verify', '--verbose', $Out)

$size = [Math]::Round((Get-Item -LiteralPath $Out).Length / 1KB)
Write-Host ''
Write-Host ("  APK: {0} КБ" -f $size)
Write-Host ("  файл: {0}" -f $Out)
Write-Host ''
