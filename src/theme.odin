package main

import rl "vendor:raylib"

// ---------- tema: cores e tipografia da interface ----------
// Toda cor de "chrome" (fundos, modais, menus, controles, estados) sai daqui. Cor nova na
// UI = token novo aqui, não literal no meio do draw — literais soltos foram o que deixou
// modais, menus e cards cada um num cinza ligeiramente diferente.
// Ficam FORA do tema (literais de propósito): a arte dos ícones de efeitos/transições,
// o HUD de profiler (debug), os presets de cor do texto do usuário e as cores do vídeo.

// superfícies, do mais fundo ao mais alto. Três níveis de painel mantêm a separação sem
// depender de bordas pesadas.
GUTTER   :: rl.Color{ 9, 11, 16, 255 }  // calha escura ENTRE painéis (é ela que separa, não uma borda)
TOPBAR   :: rl.Color{ 16, 18, 24, 255 }
BG       :: rl.Color{ 20, 23, 30, 255 }
SUNK     :: rl.Color{ 20, 24, 32, 255 }  // rebaixado: trilho de scroll, régua, faixas de fundo
PANEL2   :: rl.Color{ 25, 29, 38, 255 }
SURFACE  :: rl.Color{ 36, 41, 53, 255 }  // cartão de modal
POPUP    :: rl.Color{ 36, 41, 53, 250 }  // menus, popups (mesmo tom do modal, quase opaco)
TOOLTIP  :: rl.Color{ 16, 19, 27, 242 }
PANEL    :: rl.Color{ 32, 36, 46, 255 }
CONTROL  :: rl.Color{ 48, 55, 69, 255 }  // fundo de botão/chip/campo em repouso
SEL_BG   :: rl.Color{ 41, 62, 80, 255 }  // linha/badge selecionado (não-accent)
HOVER    :: rl.Color{ 60, 69, 87, 255 }
TRACK_BG :: rl.Color{ 55, 63, 80, 255 }  // trilho de barra de progresso
GRIP     :: rl.Color{ 88, 100, 121, 255 }  // pegador/scroll em repouso
SCRIM    :: rl.Color{ 0, 0, 0, 150 }     // escurece o fundo atrás de modal

// linhas
LINE     :: rl.Color{ 66, 76, 96, 255 }
SEP      :: rl.Color{ 52, 61, 78, 190 }  // separador sutil entre trilhas

// texto
TEXT     :: rl.Color{ 242, 245, 252, 255 }
MUTED    :: rl.Color{ 178, 189, 206, 255 }
DISABLED :: rl.Color{ 117, 129, 151, 255 }
INK      :: rl.Color{ 8, 27, 30, 255 }  // texto/ícone escuro sobre fundo claro (accent, âmbar)
KNOB     :: rl.Color{ 237, 246, 255, 255 } // botão de slider

// marca
ACCENT    :: rl.Color{ 69, 227, 202, 255 }
ACCENT_D  :: rl.Color{ 8, 120, 110, 255 }
ACCENT_BG :: rl.Color{ 22, 62, 64, 255 } // fundo de aba ativa
PLAYHEAD  :: rl.Color{ 255, 97, 118, 255 }

// estados
DANGER   :: rl.Color{ 224, 96, 88, 255 }
DANGER_D :: rl.Color{ 170, 60, 60, 255 }  // fundo de estado "ligado" vermelho (trilha muda)
WARN     :: rl.Color{ 245, 202, 84, 255 }
LOCKED   :: rl.Color{ 210, 160, 50, 255 }
SUCCESS  :: rl.Color{ 90, 200, 120, 255 }
INFO     :: rl.Color{ 120, 190, 230, 255 }
SELECT   :: rl.Color{ 140, 184, 244, 255 } // seleção por retângulo (marquee) e marcados

// timeline
LANE_A        :: rl.Color{ 24, 28, 37, 255 } // trilhas alternadas
LANE_B        :: rl.Color{ 28, 33, 44, 255 }
CLIP          :: rl.Color{ 48, 76, 122, 255 }
CLIP_HDR      :: rl.Color{ 64, 101, 156, 255 }
AUDIOCLIP     :: rl.Color{ 32, 83, 78, 255 }
TEXTCLIP      :: rl.Color{ 73, 55, 101, 255 }
TEXTCLIP_EDGE :: rl.Color{ 150, 119, 204, 255 }
TEXTCLIP_INK  :: rl.Color{ 235, 223, 255, 255 }
TRACK_VIDEO   :: rl.Color{ 104, 158, 255, 255 }
TRACK_AUDIO   :: rl.Color{ 57, 207, 170, 255 }
TRACK_HIDDEN  :: rl.Color{ 101, 116, 140, 255 }
WAVE          :: rl.Color{ 80, 219, 177, 255 }
WAVE_BG       :: rl.Color{ 18, 53, 50, 255 }
WAVE_BASE     :: rl.Color{ 50, 100, 91, 255 }

// preview
PV_BACK  :: rl.Color{ 16, 19, 26, 255 }    // fundo do visor FORA do quadro de saída: escuro (o vídeo é
                                           // o destaque), mas não preto — o quadro preto ainda se distingue
PV_EDGE  :: rl.Color{ 255, 255, 255, 22 }  // contorno do quadro de saída: só um fio, não uma moldura

// inspetor
INSP_HDR     :: rl.Color{ 41, 47, 60, 255 } // um degrau acima do PANEL: cabeçalho destacado sem borda
INSP_HDR_HOT :: rl.Color{ 52, 62, 80, 255 }

// mesma cor com outra opacidade (0..255). `fa` (preview.odin) MULTIPLICA a opacidade;
// esta SUBSTITUI — é a que os tokens usam p/ variantes translúcidas.
alpha :: proc(c: rl.Color, a: u8) -> rl.Color { return { c.r, c.g, c.b, a } }

// ---------- escala tipográfica ----------
// Cinco tamanhos (antes eram oito soltos, 10..18). O txt() ainda multiplica por g_us.
FS_XS :: 11 // legenda: régua, selos, nomes de mídia, dicas
FS_SM :: 12 // secundário: rótulos de controles densos
FS_MD :: 13 // corpo: texto padrão de painéis, menus, formulários
FS_LG :: 15 // título: cabeçalho de modal/painel, timecode
FS_XL :: 18 // destaque
