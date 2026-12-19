param([Parameter(Mandatory=$true)][string]$Video)
$ErrorActionPreference = 'Stop'
$file = Get-Item -LiteralPath $Video
$probe = ffprobe -v error -select_streams v:0 -show_entries stream=codec_name,width,height,start_time:stream_side_data=rotation -of json $file.FullName | ConvertFrom-Json
$stream = $probe.streams[0]
if ($stream.codec_name -ne 'av1' -or ($stream.width * 9 -ne $stream.height * 16) -or $stream.side_data_list.rotation -or [math]::Abs([double]$stream.start_time) -gt 0.001) {
    throw 'Use an unrotated 16:9 AV1 video starting at zero.'
}
$stamp = $file.LastWriteTimeUtc.ToFileTimeUtc() - 116444736000000000
$dest = Join-Path $env:TEMP "odin_preview_v1_$($file.Length)_$stamp.mp4"
if ((Test-Path -LiteralPath $dest) -and (Test-Path -LiteralPath "$dest.source") -and ([IO.File]::ReadAllText("$dest.source") -eq $file.FullName)) { Write-Output $dest; return }
$part = "$dest.$PID.tmp.mp4"
try {
    ffmpeg -xerror -abort_on empty_output -hide_banner -loglevel error -stats -stats_period 20 -nostdin -n -hwaccel cuda -hwaccel_output_format cuda -c:v av1_cuvid -resize 1280x720 -i $file.FullName -map 0:v:0 -an -sn -fps_mode passthrough -c:v h264_nvenc -preset p2 -g 6 -bf 0 -b:v 3M -maxrate 4M -bufsize 6M $part
    if ($LASTEXITCODE -ne 0) { throw 'FFmpeg failed' }
    $file.Refresh()
    if (($file.LastWriteTimeUtc.ToFileTimeUtc() - 116444736000000000) -ne $stamp) { throw 'Source changed' }
    [IO.File]::Move($part, $dest)
    [IO.File]::WriteAllText("$dest.source", $file.FullName)
    Write-Output $dest
} finally {
    if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part }
}
