; ============================================================================
;  Instalador do Editor de Vídeo (Inno Setup 6.3+)
;  Empacota: editor.exe + ffmpeg/ffprobe + Whisper (stt\ : cli + small/Maximo)
;  ao lado do exe (init_paths acha o ffmpeg no PATH; o STT procura EXE_DIR\stt).
;
;  Como gerar o instalador:
;    1) Instale o Inno Setup 6 (https://jrsoftware.org/isdl.php)
;    2) Compile este arquivo:
;         "C:\Program Files (x86)\Inno Setup 6\ISCC.exe" setup.iss
;       (ou abra setup.iss no Inno Setup e clique em Build > Compile)
;    3) O Setup sai em:  dist\Output\EditorDeVideo-Setup.exe
; ============================================================================

#define MyAppName "Editor de Vídeo"
#define MyAppVersion "1.0.0"
#define MyAppPublisher "ezekuiel100"
#define MyAppExeName "editor.exe"

; Never emit an installer which silently omits AI runtime/models.
#if !FileExists("dist\cutout-bundle\bundle.json") || !FileExists("dist\cutout-bundle\cutout-runtime\python.exe")
  #error "Run fetch-cutout.ps1 to prepare and verify the offline AI bundle."
#endif
#if !FileExists("dist\cutout-bundle\cutout\models\fast\model.safetensors") || !FileExists("dist\cutout-bundle\cutout\models\detailed\model.safetensors")
  #error "Both SAM2 checkpoints are required. Run fetch-cutout.ps1."
#endif

[Setup]
; AppId identifica o app para atualizações/desinstalação — NÃO mude entre versões.
AppId={{A7E4C1F2-3B6D-4E8A-9C2F-1D5B7E9A0C34}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
; Só faz sentido em Windows 64-bit (o ffmpeg e o editor são x64).
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=dist\Output
OutputBaseFilename=EditorDeVideo-Setup
Compression=lzma2/max
SolidCompression=yes
LZMANumBlockThreads=4
LZMABlockSize=65536
LZMAUseSeparateProcess=yes
; CUDA + modelos podem ultrapassar o limite de um unico arquivo do Setup.
DiskSpanning=yes
DiskSliceSize=2000000000
WizardStyle=modern
; Ícone do próprio instalador (o atalho e o .exe usam o ícone embutido no editor.exe).
SetupIconFile=icon.ico
; Mostra a licença GPL do ffmpeg empacotado (obrigação de redistribuição).
LicenseFile=dist\LICENSE-ffmpeg.txt
UninstallDisplayIcon={app}\{#MyAppExeName}

[Languages]
Name: "brazilianportuguese"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "dist\cutout-bundle\cutout\*"; DestDir: "{app}\cutout"; Excludes: "__pycache__\*,*.pyc"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "dist\cutout-bundle\cutout-runtime\*"; DestDir: "{app}\cutout-runtime"; Excludes: "__pycache__\*,*.pyc"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "dist\cutout-bundle\bundle.json"; DestDir: "{app}\cutout"; Flags: ignoreversion
Source: "dist\VC_redist.x64.exe"; DestDir: "{tmp}"; Flags: deleteafterinstall
Source: "editor.exe";               DestDir: "{app}"; Flags: ignoreversion
Source: "dist\ffmpeg.exe";          DestDir: "{app}"; Flags: ignoreversion
Source: "dist\ffprobe.exe";         DestDir: "{app}"; Flags: ignoreversion
Source: "dist\LICENSE-ffmpeg.txt";  DestDir: "{app}"; Flags: ignoreversion
Source: "dist\*.dll";               DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
; fontes de texto empacotadas (Roboto, Apache 2.0)
Source: "fonts\*"; DestDir: "{app}\fonts"; Flags: ignoreversion
; Whisper: motor + ggml-small. skipifsourcedoesntexist se o fetch-stt ainda nao rodou.
Source: "stt\*"; DestDir: "{app}\stt"; Flags: ignoreversion recursesubdirs createallsubdirs skipifsourcedoesntexist

[Icons]
Name: "{group}\{#MyAppName}";               Filename: "{app}\{#MyAppExeName}"
Name: "{group}\Desinstalar {#MyAppName}";   Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}";         Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{tmp}\VC_redist.x64.exe"; Parameters: "/install /quiet /norestart"; StatusMsg: "Preparando bibliotecas do motor de IA..."; Flags: waituntilterminated
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; Flags: nowait postinstall skipifsilent
