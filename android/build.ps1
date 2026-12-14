param([switch]$Install)
$ErrorActionPreference = 'Stop'
if (-not $env:JAVA_HOME -or -not (Test-Path "$env:JAVA_HOME\bin\java.exe")) {
    $studioJdk = 'C:\Program Files\Android\Android Studio\jbr'
    if (Test-Path "$studioJdk\bin\java.exe") { $env:JAVA_HOME = $studioJdk }
    else { throw 'Instale o Android Studio ou configure JAVA_HOME com JDK 17 ou superior.' }
}
if (-not (Test-Path (Join-Path $PSScriptRoot 'local.properties'))) {
    $sdkPath = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { "$env:LOCALAPPDATA\Android\Sdk" }
    if (-not (Test-Path $sdkPath)) { throw 'Configure ANDROID_HOME ou abra android/ no Android Studio e instale o SDK.' }
    $propertyPath = $sdkPath.Replace('\','/').Replace(':','\:')
    Set-Content (Join-Path $PSScriptRoot 'local.properties') "sdk.dir=$propertyPath" -Encoding ascii
}
Push-Location $PSScriptRoot
try {
    & .\gradlew.bat testDebugUnitTest lintDebug assembleDebug
    if ($LASTEXITCODE -ne 0) { throw 'A compilação ou as verificações falharam.' }
    if ($Install) {
        & .\gradlew.bat installDebug
        if ($LASTEXITCODE -ne 0) { throw 'Não foi possível instalar no aparelho.' }
    }
} finally { Pop-Location }
