import 'package:flutter/material.dart';

import 'package:tk_music/domain/entities/audio_channels.dart';

String channelSideLabel(AudioChannels channels) => switch (channels) {
      AudioChannels.both => 'Suenan los dos lados (L y R)',
      AudioChannels.left => 'Suena solo el lado izquierdo (L)',
      AudioChannels.right => 'Suena solo el lado derecho (R)',
    };

/// Botones L y R de un dispositivo: cada uno se prende y se apaga, y siempre
/// queda al menos uno. [value] `null` = ese dispositivo no puede separar los
/// lados (versión anterior de TK Music): quedan deshabilitados.
class ChannelSideButtons extends StatelessWidget {
  const ChannelSideButtons({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final AudioChannels? value;
  final ValueChanged<AudioChannels> onChanged;

  @override
  Widget build(BuildContext context) {
    final current = value ?? AudioChannels.both;
    final buttons = SegmentedButton<AudioChannels>(
      showSelectedIcon: false,
      multiSelectionEnabled: true,
      style: const ButtonStyle(visualDensity: VisualDensity.compact),
      segments: const [
        ButtonSegment(
          value: AudioChannels.left,
          label: Text('L'),
          tooltip: 'Lado izquierdo',
        ),
        ButtonSegment(
          value: AudioChannels.right,
          label: Text('R'),
          tooltip: 'Lado derecho',
        ),
      ],
      selected: {
        if (current.hasLeft) AudioChannels.left,
        if (current.hasRight) AudioChannels.right,
      },
      onSelectionChanged: value == null
          ? null
          : (sides) {
              // Los dos apagados no se permiten: el último lado queda prendido.
              if (sides.isEmpty) return;
              onChanged(
                sides.length == 2 ? AudioChannels.both : sides.single,
              );
            },
    );
    if (value != null) return buttons;
    return Tooltip(
      message: 'Este dispositivo necesita la última versión de TK Music para '
          'elegir el lado',
      child: buttons,
    );
  }
}
