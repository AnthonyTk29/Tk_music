# Copia local parchada

Este es `just_audio` 0.10.6 (de pub.dev, sin `example/` ni `test/`), con un
solo agregado para **Android** e **iOS**: elegir qué lado (L/R) de una canción estéreo
suena. Lo usa "Canales por dispositivo" de Sincronizar. just_audio no expone
los procesadores de audio de ExoPlayer ni los de AVPlayer, así que no se puede hacer desde afuera.

- `ChannelSideAudioProcessor.java` (nuevo): copia el lado elegido a los dos
  parlantes. Con los dos lados, las muestras pasan idénticas.
- `AudioPlayer.java`: suma ese procesador a la salida de ExoPlayer y atiende
  `tkSetChannelSide`.
- `TKChannelSide.h/.m` (nuevos): lo mismo en iOS/macOS, con un
  `MTAudioProcessingTap` sobre cada canción. `AudioPlayer.m` lo engancha y
  atiende `tkSetChannelSide`; el podspec suma `MediaToolbox`.
- `lib/just_audio.dart`: `AudioPlayer.tkSetChannelSide(0 | 1 | 2)`.

El proyecto usa esta copia vía `dependency_overrides` en el `pubspec.yaml`
raíz.

## Si se actualiza esta copia

Hay que repetir el cambio en la versión nueva. El diff exacto está en
[`patches/just_audio-channel-side.patch`](../../patches/just_audio-channel-side.patch).
