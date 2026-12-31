import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tk_music/core/platform.dart';
import 'package:tk_music/presentation/widgets/app_header.dart';
import 'package:tk_music/services/channel_split_settings.dart';
import 'package:tk_music/services/floating_mode_settings.dart';
import 'package:tk_music/services/live/floating_bubble_controller.dart';
import 'package:tk_music/services/playback_settings.dart';

/// Ajustes de cómo suena y se ve la reproducción.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = PlaybackSettings.instance;
    final floating = FloatingModeSettings.instance;
    final bubble = FloatingBubbleController.instance;
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Scaffold(
      appBar: AppBar(title: const AppHeaderTitle(section: 'Ajustes')),
      body: ListenableBuilder(
        listenable: settings,
        builder: (context, _) => ListenableBuilder(
          listenable: floating,
          builder: (context, _) => ListenableBuilder(
            listenable: bubble ?? floating,
            builder: (context, _) => Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: ListView(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  children: [
                    const _Header('Reproducción'),
                    SwitchListTile(
                      secondary: const Icon(Icons.volume_up_outlined),
                      title: const Text('Volumen parejo'),
                      subtitle: const Text(
                          'Todas las canciones suenan igual de fuerte, sin tener '
                          'que tocar el volumen entre una y otra'),
                      value: settings.normalizeVolume,
                      onChanged: settings.setNormalizeVolume,
                    ),
                    ListTile(
                      leading: const Icon(Icons.compare_arrows),
                      title: const Text('Fundido entre canciones'),
                      subtitle: Text(settings.crossfadeSeconds == 0
                          ? 'Apagado: una canción sigue a la otra sin pausa'
                          : '${settings.crossfadeSeconds} segundos de cruce'),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Slider(
                        value: settings.crossfadeSeconds.toDouble(),
                        min: 0,
                        max: 12,
                        divisions: 12,
                        label: settings.crossfadeSeconds == 0
                            ? 'Apagado'
                            : '${settings.crossfadeSeconds} s',
                        onChanged: (v) =>
                            settings.setCrossfadeSeconds(v.round()),
                      ),
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.speed),
                      title: const Text('Cruzar sobre el pulso'),
                      subtitle: Text(hasNativeAudioAnalysis
                          ? 'Analiza el ritmo de cada canción para que el cruce '
                              'caiga en el golpe y con los tempos emparejados, como '
                              'un DJ'
                          : 'Necesita el análisis de audio (Android o Windows)'),
                      value: settings.beatMatching && hasNativeAudioAnalysis,
                      onChanged: hasNativeAudioAnalysis &&
                              settings.crossfadeSeconds > 0
                          ? settings.setBeatMatching
                          : null,
                    ),
                    const _Header('Sincronizar'),
                    ListenableBuilder(
                      listenable: ChannelSplitSettings.instance,
                      builder: (context, _) => SwitchListTile(
                        secondary: const Icon(Icons.surround_sound_outlined),
                        title: const Text('Canales por dispositivo (L / R)'),
                        subtitle: const Text(
                            'Cuando este dispositivo transmite o es anfitrión, '
                            'agrega los botones L y R para elegir qué lado suena '
                            'en cada equipo. Apagado, todos oyen el sonido completo'),
                        value: ChannelSplitSettings.instance.enabled,
                        onChanged: ChannelSplitSettings.instance.setEnabled,
                      ),
                    ),
                    if (supportsLiveAudio) ...[
                      const _Header('Burbuja flotante'),
                      SwitchListTile(
                        secondary: const Icon(Icons.headphones),
                        title: const Text('Modo flotante'),
                        subtitle: Text(bubble?.permissionMissing == true
                            ? bubble!.permissionMessage!
                            : isDesktopPlatform
                                ? 'Muestra la burbuja encima de otras ventanas, como el '
                                    'navegador. No hace falta una sesión para verla.'
                                : 'Muestra la burbuja encima de otras apps, como '
                                    'YouTube. Enlaza los dispositivos en Transmitir '
                                    'sonido. Para transmitir hace falta Android 10 '
                                    'o superior.'),
                        value: floating.enabled,
                        onChanged: (value) {
                          final controller = FloatingBubbleController.instance;
                          if (controller != null) {
                            unawaited(controller.setEnabled(value));
                          } else {
                            unawaited(floating.setEnabled(value));
                          }
                        },
                      ),
                      if (bubble?.permissionMissing == true)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton(
                              onPressed: () =>
                                  unawaited(bubble!.retryPermission()),
                              child: const Text('Reintentar permiso'),
                            ),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: Text(
                          isDesktopPlatform
                              ? '1. Abre el video o la música que quieras.\n'
                                  '2. Haz clic en la burbuja y elige los dispositivos.\n'
                                  '3. Pulsa "Transmitir". Para quitarla, clic derecho '
                                  'y "Ocultar burbuja".'
                              : '1. Abre la app de video o música que quieras.\n'
                                  '2. Toca la burbuja y elige los dispositivos.\n'
                                  '3. Toca "Transmitir". Para quitarla, arrástrala '
                                  'a la X.',
                          style: muted,
                        ),
                      ),
                    ],
                    const _Header('Pantalla'),
                    SwitchListTile(
                      secondary: const Icon(Icons.image_search),
                      title: const Text('Buscar carátulas en internet'),
                      subtitle: const Text(
                          'Para las canciones que no traen imagen en el archivo '
                          '(gratis; solo se envía artista y álbum o título)'),
                      value: settings.onlineArtwork,
                      onChanged: settings.setOnlineArtwork,
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.palette_outlined),
                      title: const Text('Colores según la carátula'),
                      subtitle: const Text(
                          '"Reproduciendo" toma el color del disco que suena'),
                      value: settings.artworkColors,
                      onChanged: settings.setArtworkColors,
                    ),
                    const _Header('Letras'),
                    SwitchListTile(
                      secondary: const Icon(Icons.lyrics_outlined),
                      title: const Text('Buscar letras en internet'),
                      subtitle: const Text(
                          'Si la canción no trae la letra, la busca en LRCLIB '
                          '(gratis; solo se envía título, artista, álbum y '
                          'duración)'),
                      value: settings.onlineLyrics,
                      onChanged: settings.setOnlineLyrics,
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: Text(
                        'También se usan las letras guardadas dentro del MP3 y los '
                        'archivos .lrc con el mismo nombre que la canción, en la '
                        'misma carpeta.',
                        style: muted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        text,
        style: theme.textTheme.labelLarge
            ?.copyWith(color: theme.colorScheme.primary),
      ),
    );
  }
}
