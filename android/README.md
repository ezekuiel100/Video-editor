# Editor Mobile — Android

Versão 0.7 do editor em Kotlin, Jetpack Compose e Media3, independente do aplicativo Windows em Odin. Android 10 ou superior (API 29).

## Recursos desta etapa

- Importar um ou vários vídeos pelo seletor de documentos do Android.
- Importar fotos pelo botão **Fotos**, misturando fotos e vídeos na sequência. Cada foto começa com 3 segundos; selecione-a e use **Duração** para definir de 0,1 a 300 segundos, aceitando vírgula ou ponto decimal. Texto, música e enquadramento também se aplicam às fotos. A duração é salva e pode ser desfeita.
- Prévia da sequência com áudio, reprodução/pausa e cursor por clipe.
- Selecionar, ordenar, aparar, dividir, silenciar e excluir clipes.
- Timeline com miniaturas de fotos/vídeos, horário de início, duração e cursor de reprodução. O controle **Zoom** amplia ou reduz os blocos por duração (com largura mínima/máxima para facilitar o toque). Deslize para navegar; segure um clipe e arraste para reordenar, aproximando das bordas para rolar. Soltar salva uma única edição, que pode ser desfeita. As miniaturas representam o arquivo de origem, sem texto ou enquadramento aplicado; falhas de leitura mostram um marcador.
- Ajustar o volume original de cada clipe, de 0 a 100%.
- Texto por clipe (até 120 caracteres, no topo, centro ou rodapé), na prévia e no vídeo exportado.
- Importar uma música, com volume separado e opção de repetir até o fim do projeto.
- **Transições**, abaixo da timeline: corte direto, passagem pelo preto ou pelo branco, de 0,2 a 2 segundos, entre todos os clipes. A duração total não muda; cada metade é limitada à metade do clipe vizinho. Não há sobreposição/crossfade de imagens nesta versão.
- **Fades** na barra do clipe e **Fades da música** abaixo da trilha: entrada e saída independentes de 0 a 5 segundos. Zero desativa. Cada lado é limitado à metade do áudio editado. Na música repetida, os fades ocorrem somente no começo/fim da trilha completa; sem repetição, acompanham o fim real da música. Cortar/dividir preserva os valores e os adapta à nova duração. Tudo é salvo, pode ser desfeito e se aplica na prévia/exportação.
- Desfazer as últimas 30 edições durante a sessão.
- Salvamento automático de um projeto local, incluindo música, volumes e textos. Projetos da versão 0.1 são lidos automaticamente.
- Formato do projeto: vertical 9:16, quadrado 1:1 ou horizontal 16:9. Um projeto novo adota o formato do primeiro vídeo importado.
- Enquadramento por clipe: **Ajustar** (vídeo inteiro, com faixas pretas) ou **Preencher** (ocupa o quadro e corta as sobras), com zoom até 3x e posição horizontal/vertical. Ajuste arrastando ou usando pinça sobre a prévia, ou pelos controles deslizantes.
- Exportar a sequência em MP4 (H.264/AAC), em 720p ou 1080p (lado menor: 1080p vertical = 1080×1920, quadrado = 1080×1080), para `Movies/EditorMobile` na galeria.
- Exportação em segundo plano com progresso e cancelamento pelo editor ou pela notificação. O cancelamento remove o arquivo temporário.

O aplicativo não solicita acesso amplo ao armazenamento nem usa servidor. Ele mantém permissão de leitura somente para os vídeos escolhidos. Os originais são preservados. Mover ou excluir um arquivo de origem pode impedir a reprodução e exportação do projeto.

## Compilar

Abra esta pasta no Android Studio. Instale o SDK Android API 37 e aceite as licenças. O projeto usa Gradle 9.4.1, Android Gradle Plugin 9.2.1 e o Kotlin integrado ao AGP. Use o JDK do Android Studio ou um JDK compatível com o Gradle.

No PowerShell, nesta pasta:

```powershell
.\build.ps1
# Com emulador ou celular conectado:
.\build.ps1 -Install
```

Alternativamente, com `JAVA_HOME` configurado:

```powershell
.\gradlew.bat testDebugUnitTest lintDebug assembleDebug
```

APK de desenvolvimento: `app/build/outputs/apk/debug/app-debug.apk`. O primeiro build baixa as dependências; o aplicativo instalado funciona offline. O APK de desenvolvimento não é uma versão assinada para distribuição na Play Store.

## Como usar

1. Toque em **+ Vídeos** e escolha arquivos disponíveis no aparelho.
2. Toque em um clipe para selecioná-lo; use **Antes/Depois** para ordenar.
3. Em **Aparar**, ajuste as duas bordas. Para **Dividir**, posicione o cursor dentro do clipe e pause.
4. Escolha o formato acima da prévia. Para ajustar um clipe, toque em **Enquadrar**, posicione e toque em **Aplicar** (ou **Aplicar a todos**).
5. Use **Exportar** e escolha a resolução. No Android 13 ou superior, permita notificações para acompanhar o progresso e cancelar pela barra de notificações. Se recusar, a exportação continua e você pode acompanhar pelo editor.

Na barra de ferramentas do clipe, deslize horizontalmente para encontrar **Texto** e **Volume**. O texto aparece durante todo o clipe; dividir um clipe preserva o texto e o volume nas duas partes. Para usar textos em trechos diferentes, divida o clipe e edite cada parte. O texto branco usa fundo escuro e quebra automática em até quatro linhas.

Na seção **MÚSICA**, abaixo das ferramentas, use **+ Música** para importar um áudio pelo seletor de arquivos. Use **Ajustar música** para mudar o volume, ativar/desativar a repetição ou remover a faixa. A música começa no início do projeto, acompanha os saltos e cortes na prévia e nunca prolonga o vídeo exportado. Uma faixa curta sem repetição toca uma vez; o restante mantém somente o áudio dos clipes. Ao aumentar os dois volumes, confira a mixagem para evitar saturação.

## Limites e próximas etapas

Esta etapa trabalha com uma sequência de vídeos e fotos, texto e uma faixa de música. Efeitos avançados, enquadramento animado e recursos de IA ainda não foram implementados. Os projetos Android não abrem arquivos `.ovp` do desktop. A música ainda não tem corte nem deslocamento; o texto usa estilo e tamanho fixos, proporcionais à imagem. Fotos são estáticas, incluindo arquivos animados, e usam 30 quadros por segundo na exportação.

Você pode minimizar o editor ou bloquear a tela durante a exportação. Forçar a parada do aplicativo, reiniciar o aparelho ou atingir o limite de execução do sistema interrompe o trabalho. Nesse caso, inicie outra exportação. O formato e o desempenho dependem dos decodificadores/codificadores do aparelho; mídias incompatíveis mostram erro. A resolução solicitada pode ser adaptada pelo Media3 ao que o codificador suporta. O enquadramento é fixo durante o clipe; para mudá-lo no meio, divida o clipe. Projetos da versão 0.2 abrem em 16:9 com enquadramento **Ajustar**.

## Organização

- `Clip.kt`: decisões de corte e divisão, com testes de limites e offsets.
- `EditorViewModel.kt`: operações do editor, importação, histórico e controles de exportação.
- `ExportService.kt` mantém a exportação ativa em segundo plano e atualiza a notificação.
- `ProjectStore.kt`: persistência atômica do projeto.
- `VideoExporter.kt`: composição Media3 e publicação na galeria.
- `ProjectComposition.kt`: efeitos, mixagem e texto compartilhados por prévia e exportação.
- `MainActivity.kt`: interface e reprodução da sequência.

## Validação desta versão

Na versão 0.6, os 25 testes unitários, `lintDebug` e `assembleDebug` passaram. A exportação no emulador confirmou passagem pelo preto nas bordas de 2,5 e 5,5 segundos, sem alterar os 7,498 segundos do projeto. Análise do áudio com tons distintos confirmou fades de 1 segundo no clipe aparado e na trilha repetida, mantendo a música em volume constante nas repetições intermediárias. Os controles e valores salvos foram conferidos após reiniciar o aplicativo. Ainda falta validação em celular físico.

Na versão 0.5, `testDebugUnitTest` (20 testes), `lintDebug` e `assembleDebug` passaram. No emulador foram conferidos miniaturas de foto/vídeo, zoom, arraste nos dois sentidos, novos horários dos clipes, restauração da ordem ao reiniciar e desfazer a reordenação. Os testes de ordem rejeitam IDs ausentes, duplicados ou antigos e verificam preservação das edições e da duração total. Testes em aparelho físico e com projetos longos ainda são necessários.

Na versão 0.4, os 18 testes unitários, `lintDebug` e `assembleDebug` passaram. Os testes de fotos cobrem mudança de duração após divisão, preservação de texto/enquadramento e rejeição de duração zero. A validação de fotos em aparelho físico ainda está pendente.

No emulador, a foto foi importada pelo seletor e sua duração alterada de 3 para 2,5 segundos usando vírgula decimal; o valor foi preservado após reiniciar. A sequência de dois vídeos (4,998 s) e uma foto (2,5 s) foi exportada: FFprobe confirmou H.264 em 720×720 com duração de 7,498 s e áudio AAC. Um quadro no segundo 6 foi extraído para conferir a presença da foto.

`testDebugUnitTest`, `lintDebug` e `assembleDebug` passaram. Os dez testes unitários cobrem divisão após aparar, limites das bordas, duração, offsets do cursor após reordenar, preservação de texto/posição/volume ao dividir e limites de volume.

No emulador Android API 37, foram verificados importação pelo seletor, prévia, divisão, aparo, silenciamento, reordenação, exclusão/desfazer e restauração após reiniciar. A versão 0.2 também foi instalada sobre a 0.1: os cortes antigos foram preservados, e depois música, volume e texto foram restaurados ao reabrir.

Uma sequência de 4,998 segundos com texto e música foi exportada em 1280×720 e 1920×1080; FFprobe confirmou H.264/AAC e a duração do vídeo. Quadros extraídos confirmaram texto acentuado e tamanho proporcional nas duas resoluções. Áudio de teste com tons de 440 Hz (original) e 880 Hz (música) confirmou ganho original de 50%, música com volume separado, repetição durante o clipe silenciado e interrupção da música curta quando a repetição está desligada. A reprodução atravessou a passagem entre os clipes aparados sem erro após atualizar o Media3 para 1.11.1.

Ainda é necessário testar em celulares físicos e com uma variedade maior de arquivos. A prévia usa `CompositionPlayer`, API experimental do Media3, e por isso deve receber atenção nos testes em diferentes aparelhos.

Referências: [Media3 Transformer](https://developer.android.com/media/media3/transformer/getting-started), [edição de múltiplos arquivos](https://developer.android.com/media/media3/transformer/multi-asset).
