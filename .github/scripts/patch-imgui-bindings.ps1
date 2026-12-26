param(
    [Parameter(Mandatory = $true)]
    [string]$InputPath,
    [Parameter(Mandatory = $true)]
    [string]$OutputPath
)

$text = [IO.File]::ReadAllText($InputPath)
$text = $text -replace '\[\*c\]ImGuiContext', '?*ImGuiContext'
[IO.File]::WriteAllText($OutputPath, $text)
