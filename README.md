# Editor de Vídeo

Editor de vídeo não linear para Windows, escrito em **[Odin](https://odin-lang.org/)** com **raylib**. Usa uma interface de modo imediato, FFmpeg para processar mídia e o áudio como referência para sincronizar a reprodução.

Este guia cobre o [editor para Windows](src/). Para a versão independente em Kotlin, Jetpack Compose e Media3, consulte o [guia do Android](android/README.md).

---

## Recorte de pessoa ou objeto por IA

Selecione um video na timeline e, no inspector **Video**, use **Recortar pessoa / objeto**. O cursor volta ao primeiro quadro do clipe. Clique dentro do alvo para incluir partes; **Shift+clique** marca partes a excluir. Os pontos verdes/vermelhos mostram a selecao. Clique em **Analisar trecho** para acompanhar o contorno ate o fim do clipe. A analise roda em segundo plano, mostra progresso e pode ser cancelada; o resultado anterior permanece ate a nova analise terminar. Para corrigir a selecao inicial, use **Refazer recorte IA** e adicione outros pontos. Para corrigir um trecho posterior, divida o clipe nesse ponto e refaca o recorte na metade direita.

O recorte revela as trilhas inferiores; coloque o novo fundo em uma trilha abaixo. **Inverter recorte** mantem o exterior. **Remover recorte IA** restaura o video. O resultado participa de salvar/abrir, duplicar, dividir, aparar, mudar velocidade e desfazer/refazer. Copiar apenas os ajustes para outra midia nao transfere a segmentacao, pois ela pertence ao video original.

Antes de analisar, escolha a qualidade: **Rapida** usa SAM 2.1 Tiny e mascara de ate 512 pixels; **Detalhada** usa SAM 2.1 Base Plus e mascara de ate 1024 pixels, com maior custo de tempo e cache. A escolha vale para a proxima analise; para melhorar um resultado existente, escolha Detalhada e use Refazer recorte IA. Nos dois modos, a entrada da IA preserva ate 1024 pixels no maior lado antes do processamento, e o contorno recebe antialiasing por cobertura de subpixels em vez de desfoque global. Pontos adicionais no cabelo, roupa e bracos podem ajudar a incluir essas partes; Shift+clique no fundo ajuda a excluir regioes indevidas. O modo Detalhada nao garante recuperar todos os fios de cabelo ou transparencias.

O instalador inclui Python portatil, PyTorch/Transformers, Visual C++ Redistributable x64 e os dois modelos ([SAM 2.1 Tiny](https://huggingface.co/facebook/sam2.1-hiera-tiny) e [SAM 2.1 Base Plus](https://huggingface.co/facebook/sam2.1-hiera-base-plus)). O usuario nao precisa instalar Python, rodar scripts ou baixar modelos: ambos os modos funcionam offline desde o primeiro uso. O motor fica em `cutout-runtime` e os modelos em `cutout/models`, ao lado do executavel. Uma instalacao incompleta mostra erro e pede reinstalacao, sem tentar baixar silenciosamente.

Somente ao rodar a partir do codigo-fonte: instale Python 3.12 x64 e execute `powershell -ExecutionPolicy Bypass -File setup-cutout.ps1`. Esse ambiente de desenvolvimento fica em `.cutout-runtime`; sem os modelos empacotados, a primeira analise usa o cache Hugging Face ou baixa o modelo escolhido. O build do instalador chama `fetch-cutout.ps1`, que prepara um Python independente, copia as bibliotecas e os checkpoints fixados, inclui licencas e verifica segmentacao real com ambos os modelos, cache vazio e conexoes de rede bloqueadas. O pacote pronto fica em `dist/cutout-bundle` e inclui um manifesto de versoes. Para verificar novamente: `dist/cutout-bundle/cutout-runtime/python.exe -B cutout/verify_bundle.py --root dist/cutout-bundle --ffmpeg dist/ffmpeg.exe`.

Teste opcional da integracao Odin com o pacote pronto: `odin test src -out:cutout_bundle_tests.exe -define:ODIN_TEST_THREADS=1 -define:CUTOUT_MODEL_TEST=true -define:CUTOUT_PACKAGED_TEST=true -define:ODIN_TEST_NAMES=cutout_ai_process_roundtrip`.

Usa CUDA quando disponivel, com preparacao dos quadros na GPU, atencao SDPA e precisao mista BF16 nas placas compativeis; mantem alternativa por CPU. O processamento libera imagens ja codificadas e conserva somente as memorias temporais necessarias ao tracking. O log ao lado de cada cache registra dispositivo, modelo, dimensoes, tempos e pico de memoria CUDA.

Limites desta primeira versao: mascaras em 15 quadros/s. O video mantem sua resolucao original. Movimentos rapidos, cabelo e oclusoes podem exigir dividir o trecho e refazer a selecao. Pan & Zoom e distorcao nao podem ser combinados com recorte IA na exportacao. Recorte espacial estatico, escala, posicao, rotacao, cor e velocidade sao suportados. As mascaras sao arquivos persistentes em `%LOCALAPPDATA%\OdinVideoEditor\cutout` (ate aproximadamente 4 MB/s no modo Rapida ou 16 MB/s no modo Detalhada); o `.ovp` referencia esses arquivos. Ao mover o projeto para outro computador, refaca a analise. Se o cache faltar, o inspector avisa e a exportacao e bloqueada. Fora do trecho analisado, a mascara mantem o quadro da extremidade. A exportacao continua usando os formatos ja existentes do editor; este recurso nao adiciona um formato de video com alpha.

Validacao adicional com FFmpeg e GPU reais:

```powershell
odin test src -out:cutout_feature_tests.exe -define:ODIN_TEST_THREADS=1 -define:INVARIANTS=true -define:CUTOUT_INTEGRATION_TEST=true -define:PREVIEW_GPU_TEST=true -define:ODIN_TEST_NAMES=cutout_source_timing_history_split,cutout_export_uses_alpha_and_source_offsets,cutout_ffmpeg_real_alpha,cutout_preview_gpu_alpha
```

## Keyframes

Selecione um vídeo ou uma imagem e abra o inspetor de Vídeo. Clique no losango ao lado de Escala, Posição X, Posição Y, Rotação ou Opacidade. Avance o cursor e altere o valor para criar outro ponto. Por exemplo, marque Escala em 100% no início e ajuste para 130% dois segundos depois. Textos e legendas têm esses controles no inspetor. A aba Cor oferece losangos para brilho, contraste e saturação em vídeos e imagens.

- O losango preenchido indica um ponto no tempo atual. Clique nele para remover o ponto. Clique com o botão direito para limpar a animação dessa propriedade mantendo o valor atual.
- Na barra acima dos controles, clique no nome para alternar entre as propriedades animadas. As setas navegam entre os pontos da propriedade exibida.
- Clique no modo para alternar entre Linear, Suave (acelera e desacelera) e Manter (muda ao chegar ao próximo ponto). O modo vale para toda a propriedade.
- Cada propriedade aceita até 32 pontos por clipe. O primeiro e o último valor se mantêm fora do intervalo animado. O tempo é medido em segundos de timeline a partir do início original do clipe. Dividir ou aparar preserva os pontos, inclusive os que ficam fora da parte visível.
- O projeto .ovp salva os pontos. Use uma versão com suporte a keyframes para editar e salvar novamente.

## Recursos

- **Máscaras por clipe** — selecione um vídeo ou imagem na timeline e abra **Vídeo → Máscara** no inspector. Escolha **Retângulo** ou **Elipse**, ajuste centro, largura, altura e suavidade, ou ative **Inverter** para esconder o interior. Para um círculo, ajuste as dimensões para que a largura e a altura na imagem tenham o mesmo tamanho em pixels. A região escondida revela as trilhas inferiores (ou preto, se não houver fundo). A máscara acompanha o recorte, a posição e a rotação do clipe; funciona na prévia, exportação, salvar/abrir, copiar ajustes, dividir e desfazer/refazer. Esta versão usa formas estáticas, sem desenho livre ou tracking próprio da máscara.
- **Timeline multi-trilha** — até 12 trilhas de vídeo e 12 de áudio; um só bloco por clipe (vídeo + forma de onda juntos).
- **Corte não-destrutivo** — segmentos são *colocações* que recortam um trecho da fonte; vários segmentos podem apontar pra mesma mídia sem duplicar nada.
  - Dividir no playhead (`S`), ferramenta lâmina (`B`), aparar bordas (arrastar), *ripple* / anti-sobreposição.
  - **Timeline magnética** (`M`) — clipes da mesma trilha colam uns nos outros; arrastar reordena e empurra o resto; apagar sempre fecha o vão.
- **Bin de mídia** — importação assíncrona (probe + decode + áudio numa thread por mídia), miniaturas, arrastar pra timeline.
- **Filmstrip de miniaturas** e **forma de onda real** ao longo de cada clipe.
- **Transições e fades** — dissolver, dissolve orgânico, wipes (4 direções), deslizar (4 direções), íris, flash, zoom, giro, whip, glitch, flip, zoom out, relógio, tremor; fade de vídeo (preto) de entrada/saída; fades de áudio.
  - **Transições de edit** (estilo TikTok/CapCut) — zoom punch, esticar, pixelizar, negativo, estrobo e desfoque. Corte seco no meio da janela com o efeito subindo até o corte (o desfoque cruza as opacidades). A prévia (shader) e o export (ffmpeg) usam a mesma conta (`edit_fx`); o desfoque vai em degraus no export (`boxblur` + `enable`).
- **Pilha de efeitos na prévia** — comporta todos os 32 efeitos de faixa permitidos na timeline (antes apenas quatro chegavam ao shader). O limite dos arrays da CPU e do GLSL vem da mesma constante. Teste opcional com GPU real: `odin test src -out:preview_fx_tests.exe -define:ODIN_TEST_THREADS=1 -define:PREVIEW_GPU_TEST=true -define:ODIN_TEST_NAMES=preview_fx_stack_gpu` (janela oculta; exige OpenGL 3.3). Isso remove o truncamento da pilha; não garante equivalência pixel a pixel entre todos os filtros do shader e do ffmpeg.
- **Desfoque local** — efeito de faixa que desfoca só uma região (quadrado ou círculo, posição e tamanho no preview); o **Desfoque** continua valendo para o quadro inteiro.
- **Motion tracking do desfoque local** ? posicione o cursor dentro do efeito, arraste o alvo sobre uma regi?o com detalhes e clique em **Rastrear a partir daqui** nas configura??es do efeito. A an?lise roda em segundo plano, com progresso e cancelamento, e analisa a posi??o a 15 quadros/s, usando refer?ncia fixa, atualiza??o conservadora e busca em v?rias escalas. A trajet?ria funciona na pr?via e no export, ? salva no `.ovp` e participa de desfazer/refazer. Para corrigir, pause no ponto desejado e arraste o alvo ou ajuste Centro X/Y; rastrear novamente substitui o trecho a partir desse ponto.
  - Primeira vers?o: v?deos sem transforma??o/recorte, analisa at? o fim do trecho e distribui at? 451 pontos por efeito ao longo da dura??o (trechos longos t?m menos pontos por segundo), sem atravessar o fim do clipe ou o in?cio de outro clipe vis?vel acima dele. Funciona tamb?m com fontes longas, sem depender do cache da pr?via. Anima a posi??o da m?scara; tamanho e rota??o permanecem manuais, sem reconhecimento de identidade. Tenta recuperar a refer?ncia por at? 2 segundos sem aprender com quadros incertos. Se n?o recuperar, mant?m a ?ltima posi??o, informa permanentemente que a trajet?ria ? parcial e leva o cursor ao ?ltimo ponto v?lido para revis?o; antes/depois dos pontos gravados, mant?m a posi??o da extremidade. Cortes, oclus?es e movimentos r?pidos podem exigir corre??o. Para maior precis?o em trechos longos, divida o efeito.
- **Chroma key** — remove fundo verde ou azul. Coloque o fundo em V1, o green screen em V2 e solte o efeito numa trilha **acima** do green screen (efeitos não podem cobrir o clipe na mesma trilha). Similaridade e suavidade ajustáveis.
- **Transform no preview** — mover, escalar, recorte (crop), distorção; tudo WYSIWYG com o export.
- **Controles de áudio por segmento** — volume (0–200%), mudo, fade in/out. Sobreposições da mesma mídia contribuem separadamente na prévia, inclusive cópias idênticas e offsets menores que 50 ms, como no mix exportado. WAVs próprios são preparados também com a prévia pausada, priorizando o playhead atual; quando ainda não estiverem prontos, pode haver espera na primeira reprodução. O ganho é aplicado antes de iniciar o stream. Teste opcional de mixer real: `odin test src -out:audio_overlap_integration.exe -define:ODIN_TEST_THREADS=1 -define:AUDIO_OVERLAP_TEST=true -define:ODIN_TEST_NAMES=audio_overlap_integration` (dispositivo de áudio e ffmpeg necessários; compara RMS com `amix` sem normalização).
- **Voz para texto** — transcreve o áudio do clipe (Whisper local, modelo **Máximo** / `small`) e cria uma faixa de legendas sincronizada. GPU NVIDIA se houver. Depois de transcrever (ou no inspector da faixa → **Editar falas**) dá para corrigir, apagar ou acrescentar falas. Estilos **YouTube** (caixa), **CapCut** (contorno + maiúsculas), **Marca** (marcador amarelo) e **Sombra**. A barra mostra o percentual real (download, extração, Whisper). Motor + `ggml-small.bin` vêm em `stt/` (instalador / `fetch-stt.ps1`); o pacote CUDA baixa na primeira vez.
- **Prévia em tela cheia** — só o vídeo ocupando o monitor inteiro, com controles no rodapé (progresso, play/pause, tempo, volume, sair) que somem sozinhos e reaparecem ao mexer o mouse perto.
- **Vídeos longos** — clipes de até ~5 h via *streaming* (decode ao vivo) + áudio sob demanda em janela móvel.
- **Decode por GPU** — usa `h264_cuvid` em placas NVIDIA no *streaming* e no *scrub*, com *fallback* automático por software. O cache em RAM é **sempre por software** de propósito: o NVDEC entrega alguns frames a mais em certos arquivos (1221 em vez de 1218 num teste), e o cache indexa por `int(t*fps)` assumindo frames uniformes — o desencontro virava *judder*.
- **Export** — `ffmpeg filter_complex` reproduzindo transforms/fades/velocidade do preview.
- **Screenshot** do quadro atual (PNG/JPG) — o arquivo entra no **bin** para usar na timeline.
- **Salvar / abrir projeto** (`.ovp`), **desfazer/refazer** — inclui conteúdo, fonte, tamanho, cores e estilo de títulos/legendas, além de inserir, apagar e corrigir falas. Digitação é agrupada até Enter/perda de foco; `Ctrl+Z` encerra a edição atual e desfaz o grupo. No modal **Editar falas**, `Ctrl+Z`, `Ctrl+Y` e `Ctrl+Shift+Z` também funcionam. O histórico copia apenas os dados textuais, nunca os recursos de áudio/vídeo; fontes compartilhadas por vários segmentos continuam compartilhadas. Importar/remover itens do bin não passa a ser desfazível; remover mídia limpa o histórico.
- **Salvamento automático e recuperação** — a cada 30 segundos, se houver alterações e nenhuma edição/modal em curso, grava uma cópia separada em `%LOCALAPPDATA%/OdinVideoEditor-Recovery` (fallback: `%TEMP%`). Não sobrescreve o projeto original nem tira a indicação de alterações não salvas. A escrita usa arquivo temporário, flush e substituição somente após sucesso; cada instância tem um lock exclusivo. Após uma interrupção, o próximo lançamento oferece **Recuperar**, **Próxima cópia** e **Agora não** (Esc também adia sem apagar). O documento recuperado exige **Salvar como** via Ctrl+S; sua origem é mantida até salvar ou descartar conscientemente o documento. Salvar, Novo/Abrir confirmado e fechamento normal limpam a recuperação do documento atual. Modos `-bench`, `-shot` e `-dump-export` não usam recuperação. As cópias guardam o estado do projeto, **não duplicam os arquivos de mídia**; até os últimos 30 segundos podem não estar na cópia, e esse intervalo pode aumentar durante uma edição ou modal aberto.

---

## Requisitos

- **[Odin](https://odin-lang.org/)** — build usado no desenvolvimento: `dev-2026-06-nightly`.
- **FFmpeg e FFprobe** — para rodar a partir do código-fonte, deixe `ffmpeg.exe` e `ffprobe.exe` no `PATH`. O [instalador](#gerar-o-instalador) já inclui os dois.
- **DLLs do FFmpeg** (opcionais) — para usar o decodificador persistente ao arrastar o cursor da timeline (*scrub*), coloque `avutil-61.dll`, `swscale-10.dll`, `swresample-7.dll`, `avcodec-63.dll` e `avformat-63.dll` ao lado de `editor.exe`. Use as versões indicadas porque o código acessa campos específicos das estruturas dessas bibliotecas.
- **Windows** — usa `core:sys/windows` (diálogo de arquivo `GetOpenFileNameW`, *Job Objects* pra não deixar ffmpeg órfão).
- **GPU NVIDIA** *(opcional)* — acelera o decode; sem ela, roda por software.

O raylib já vem pré-compilado com o Odin no Windows (`vendor/raylib`), não precisa instalar nada além.

---

## Compilar e rodar

```sh
odin build src -out:editor.exe
./editor.exe
```

> ⚠️ **Sempre compile pra um nome SEM espaço** (`editor.exe`). Um build pra `"video editor.exe"` (com espaço) falha ao gravar o `.exe` silenciosamente (sai com código 0 mas não gera o arquivo).

### Build de debug (com verificação de invariantes)

```sh
odin build src -debug -out:editor_debug.exe
```

Liga `check_invariants()` (roda 1×/frame validando o estado da timeline). No release é no-op.

### Testes

```sh
odin test src -out:tests.exe -define:ODIN_TEST_THREADS=1 -define:INVARIANTS=true
```

- `ODIN_TEST_THREADS=1` é **obrigatório** — os testes compartilham os globais (`segs`/`clips`/`st`).
- `INVARIANTS=true` liga o verificador durante os testes.
- Cobre parsing do ffprobe, multi-seleção de arquivos, mapa NVDEC, forma de onda (inclusive `compute_waveform` de ponta a ponta com um tom gerado pelo ffmpeg), a lógica de segmentos (corte, ripple, paredes, cadeia contígua, ganho de áudio) e a **montagem do comando de exportação**.
- O teste de ponta a ponta `export_mp4_edicoes` gera uma fonte sintética, monta a timeline e executa o comando real de exportação MP4 por CPU. Reabre o arquivo com FFmpeg e mede a ordem dos trechos, a opacidade, a escala, a posição animada por keyframes, a inversão de cores e o silêncio seguido de áudio. Exige FFmpeg com libx264 e AAC no PATH. Para rodar apenas esse teste, acrescente `-define:ODIN_TEST_NAMES=export_mp4_edicoes` ao comando acima.
- Os testes de montagem do export conferem o **texto** do comando: `export_build_args(out, gpu, dry = true)` monta a linha de comando inteira sem tocar disco, GPU nem ffmpeg, e os testes conferem o filtergraph resultante (que vem pelo **segundo retorno**, não de dentro de `args` — ver abaixo). Isso existe porque erro no export falha em silêncio — o ffmpeg aceita um grafo com o `trim` deslocado, sai com código 0 e entrega um arquivo válido com o áudio fora do lugar.
- O **filtergraph vai num arquivo** (`-filter_complex_script`), não na linha de comando: ele é a maior parte do comando (~254 chars por segmento de vídeo) e o `CreateProcessW` do Windows corta em 32767 chars — com a timeline cheia o export morria com um "Falha ao iniciar ffmpeg" sem causa. Sobra o `cmdline_len`/`CMDLINE_MAX` como rede para os inputs, que dizem a causa real em vez de falhar mudo. A opção está marcada como *deprecated* no ffmpeg novo; a alternativa (`-/filter_complex`) só existe do ffmpeg 7 em diante e o binário vem do PATH, então trocar quebraria instalações antigas.
- O **salvar projeto** segue a mesma ideia: `save_project_text()` monta o `.ovp` inteiro sem escrever em disco, e o teste confere que a contagem do cabeçalho `seg N` bate com as linhas emitidas. Perder segmento ao salvar também falha em silêncio — o arquivo sai bem-formado, só que menor.
- **Mídia ainda importando** é barrada no export e preservada no save (`segs_importing()`), e isso tem teste: o import é assíncrono, então dava para exportar um projeto recém-aberto e receber preto no lugar dos clipes que não tinham terminado o probe.
- A **janela de áudio** (qual arquivo está aberto em `c.music` — head, chunk ou OGG completo — e se ele cobre a posição pedida) é testada pelo mesmo motivo: erro ali deixa o clipe mudo ou tocando da posição errada, sem erro nenhum. Os testes montam um `rl.Music` **falso** (só `frameCount`/`sampleRate`) e por isso só exercitam os caminhos que retornam **antes** da primeira chamada ao raylib — o cabeçalho do `audio_test.odin` diz exatamente quais são, leia antes de adicionar caso novo.

### Benchmark

```sh
./editor.exe -bench "C:/caminho/video.mp4"
```

Roteiro fixo (importar → tocar → *seeks* → cortes) que mede o trabalho da main thread por frame, picos de *hitch* e RAM de pico, imprime o relatório e fecha. Use o build **release** (o `-debug` suja a medição).

---

## Gerar o instalador

Instala o editor com **ffmpeg, Python, bibliotecas de IA e ambos os modelos SAM 2.1 embutidos**. O recorte IA funciona offline desde a primeira analise, sem configuracao adicional pelo usuario. O pacote CUDA torna o instalador maior; se houver arquivos `EditorDeVideo-Setup-*.bin`, distribua-os junto com o `.exe`, na mesma pasta.

**Pré-requisitos (uma vez):**

- **[Inno Setup](https://jrsoftware.org/isdl.php) 6.3+** — `winget install JRSoftware.InnoSetup`
- **`dist/ffmpeg.exe` e `dist/ffprobe.exe`** — use um build GPL win64 com `nvenc`, `nvdec`, `libx264` e `libvorbis`. Inclua também `dist/LICENSE-ffmpeg.txt`, que o Inno Setup exibe e instala.
- **DLLs opcionais** — coloque os cinco arquivos listados em [Requisitos](#requisitos) em `third_party/ffmpeg/bin/`. O script copia os disponíveis para `dist/` e avisa se algum faltar. O Inno Setup inclui as DLLs presentes em `dist/`.
- **`stt/`** — Whisper (cli + `ggml-small.bin`). Se faltar, o `build-installer.ps1` chama `fetch-stt.ps1`.
- **Python 3.12 x64** e as dependencias de `setup-cutout.ps1` na maquina de build. `fetch-cutout.ps1` prepara `dist/cutout-bundle` e verifica os dois modelos offline antes de empacotar; o Python instalado no desenvolvedor nao e distribuido como virtualenv.
- **rc.exe** (Windows SDK) — compila o recurso do ícone.

**Gerar (um comando faz tudo):**

```powershell
powershell -ExecutionPolicy Bypass -File build-installer.ps1
```

O script compila o ícone (`icon.rc` → `icon.res`), recompila o `editor.exe` em release (sem console, com ícone), prepara/verifica o pacote offline do recorte IA, acha o `ISCC.exe` e gera o instalador em:

```
dist\Output\EditorDeVideo-Setup.exe
```

> Antes de gerar uma nova versão, atualize `MyAppVersion` em `setup.iss`. Esse valor aparece em “Adicionar ou remover programas”.

**Licenças** — ao preparar a distribuição, confira as licenças dos executáveis e das DLLs do FFmpeg incluídos no pacote.

---

## Atalhos de teclado

| Tecla | Ação |
|---|---|
| `Espaço` | Play / pause |
| `←` / `→` | 1 frame (com `Shift`: 1 s) |
| `Home` / `End` | Início / fim |
| `S` | Dividir no playhead |
| `B` | Ferramenta lâmina |
| `F` | Ajustar zoom à janela (*fit*) |
| `Esc` | Sair da lâmina / tela cheia / prévia; desselecionar |
| `Ctrl`+`Z` | Desfazer |
| `Ctrl`+`Y` / `Ctrl`+`Shift`+`Z` | Refazer |
| `Ctrl`+`S` / `Ctrl`+`O` | Salvar / abrir projeto |
| `Ctrl`+`C` / `X` / `V` | Copiar / recortar / colar |
| `Ctrl`+`D` | Duplicar |
| `Delete` / `Backspace` | Remover (com `Alt`: deixa o vão) |

Também dá pra arrastar arquivos de vídeo pra dentro da janela (vão pro bin).

---

## Como funciona (decisões de arquitetura)

- **UI *immediate-mode* à mão sobre raylib**, não ImGui (este build do Odin não traz `vendor:imgui`). A barra de título, botões e painéis são todos desenhados a cada frame.
- **Processamento de vídeo** — o editor consulta os metadados com FFprobe e usa processos FFmpeg para decodificar vídeo por *pipe* e exportar o projeto.
  - **Clipes curtos** (≤ 45 s e dentro do orçamento de RAM) são pré-decodificados **inteiros para a RAM** numa thread de fundo (`ffmpeg -f rawvideo -pix_fmt rgb24 …`), a **1280×720**. Play/seek = só indexar o frame e `UpdateTexture` → **seek instantâneo**.
  - **Clipes longos** viram **streaming** (decode ao vivo, `-ss` por seek); áudio extraído sob demanda em janela móvel.
  - **Arraste do cursor em clipes com streaming** — no caminho por software, `lav.odin` carrega as DLLs da libav e mantém o arquivo e o decodificador abertos por clipe. Assim, pequenos avanços podem reaproveitar o estado da decodificação. Se as DLLs estiverem indisponíveis ou a decodificação falhar, o editor recorre ao FFmpeg em processo separado.
- **Áudio = relógio-mestre.** A trilha é extraída para WAV e tocada via `rl.Music`; o vídeo indexa `GetMusicTimePlayed(music) * fps`. Isso mantém A/V em sincronia inclusive atravessando cortes.
- **Fonte com SDF** (Segoe UI, *signed distance field*) pra ficar nítida em qualquer tamanho — sempre via `txt()`/`txt_c()` (a fonte default do raylib não é usada).
- **Sem processos órfãos** — cada ffmpeg entra num *Job Object* do Windows com `KILL_ON_JOB_CLOSE`, então morre junto com o editor mesmo em caso de crash.
- **Tela cheia** usa `ToggleBorderlessWindowed` (cobre o monitor inteiro, inclusive a barra de tarefas) — o `ToggleFullscreen` deixava a barra de tarefas aparecer no rodapé.

### Limites atuais

| | |
|---|---|
| Mídias no bin | 1000 (`MAX_CLIPS`) |
| Segmentos na timeline | 64 (`MAX_SEGS`) |
| Trilhas | 12 vídeo + 12 áudio |
| Resolução do preview | 1280×720 (`DEC_W`×`DEC_H`; streaming alterna 720p/360p) |
| Cache em RAM | ~45 s (`CACHE_BUDGET`), ~83 MB/s a 30 fps (o orçamento é ponderado por fps: clipe de 60 fps conta em dobro) |

---

## Estrutura do projeto

```
src/                # package main (odin build src)
  main.odin         # startup, loop, globais de UI
  process.odin      # Job Objects, PATH, temps, log F4
  export.odin       # filtergraph, workers, NVENC
  project.odin      # .ovp save/load, diálogos de projeto
  segs.odin         # Seg/FxSeg, corte, ripple, invariantes, undo
  audio.odin        # janela head/chunk, mix, preview de velocidade
  media.odin        # Clip, probe, import, cache, streaming
  preview.odin      # shaders, composite, crop, fullscreen
  ui.odin           # widgets, topbar, bin, painéis, modais
  timeline_ui.odin  # draw_timeline
  stt.odin          # voz para texto (whisper.cpp)
  update.odin       # update() (input / drag / atalhos)
  lav.odin          # decodificador persistente para o scrub
  resolution.odin   # diálogo de resolução ao importar vídeo
  audio_plan.odin   # preparação do áudio para o preview
  silence.odin      # detecção e corte de silêncios
  cutout.odin       # integração com o recorte por IA
  mask.odin         # máscaras de clipe
  motion.odin       # rastreamento de movimento
  keyframes.odin    # interpolação de propriedades animadas
  key_graph.odin    # editor de curvas
  timeline_keys.odin # keyframes na timeline
  inspector.odin    # controles do inspetor
  icons.odin        # ícones da interface
  theme.odin        # tema da interface
  text_history.odin # histórico de edições de texto
  recovery.odin     # salvamento automático e recuperação
  shot.odin         # captura da janela pelo modo -shot
  *_test.odin       # testes (mesmo pacote)
  bench.odin        # modo -bench
  icon.png          # #load no main (ícone da janela)
android/            # aplicativo Android independente
landing/            # página de apresentação local (ignorada pelo Git)
editor.exe          # build release (sai na raiz)
editor_debug.exe    # build debug
build-installer.ps1 # recompila e gera o instalador (1 comando)
fetch-cutout.ps1    # prepara Python portatil + bibliotecas + modelos SAM2 offline
cutout/            # analise SAM2, empacotamento e verificacao offline
fetch-stt.ps1       # baixa whisper-cli + ggml-small para stt/
stt/                # Whisper empacotado (nao versionado)
setup.iss           # script do Inno Setup (editor + ffmpeg + IA offline)
make_icon.py        # gera icon.ico / src/icon.png (Pillow)
icon.rc / icon.ico  # recurso do ícone embutido no .exe (instalador)
dist/               # payload do instalador (ffmpeg + Setup.exe) — não versionado
```

O formato de projeto `.ovp` guarda a proporção do canvas, os caminhos das mídias e os segmentos (com transform e áudio).

### Posicionar com o teclado

Selecione o clipe na timeline e clique na imagem do player. As setas movem a imagem em 1 pixel da resolução de saída; Shift + seta move 10 pixels. Segurar a tecla repete o movimento. Ctrl+Z desfaz o movimento depois de soltar a seta. Clique na timeline para voltar a usar as setas para navegar pelos frames.

### Motion tracking de imagens e texto

Coloque uma imagem (por exemplo, um PNG transparente) ou texto em uma trilha acima do video. Selecione o clipe e posicione o cursor no inicio do trecho desejado. Clique no icone de alvo ao lado do ima na barra da timeline, ou em **Motion tracking: escolher alvo** no inspector. A imagem fica oculta durante a escolha para permitir clicar no ponto do video; Esc cancela.

Ao concluir, o centro do objeto acompanha o ponto escolhido. Arraste a imagem para ajustar seu deslocamento em relacao ao alvo. O inspector permite cancelar a analise e remover o tracking, mantendo a posicao atual. Escolher outro alvo substitui a trajetoria anterior. A trajetoria funciona no preview e na exportacao, e acompanha salvar/abrir, copiar, dividir, aparar e desfazer/refazer.

O tracking anima a posicao, sem alterar automaticamente a escala ou rotacao do objeto. A analise usa o video original da trilha inferior, sem transformacoes ou recorte, e termina no proximo corte ou fim do trecho. Em perda persistente do alvo, o resultado e indicado como parcial. Sao analisados 15 quadros/s e armazenados ate 451 pontos, com interpolacao entre eles.
