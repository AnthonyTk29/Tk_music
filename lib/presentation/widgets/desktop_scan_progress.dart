import 'package:flutter/material.dart';

import 'package:tk_music/services/desktop_library_scanner.dart';

/// Avance del primer escaneo de discos. Solo lo registra el arranque de la PC.
class DesktopScanProgress extends StatelessWidget {
  const DesktopScanProgress({super.key});

  @override
  Widget build(BuildContext context) {
    final scanner = DesktopLibraryScanner.instance;
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: scanner,
      builder: (context, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 20),
              Text('Buscando tus canciones en todos los discos…',
                  style: theme.textTheme.titleMedium,
                  textAlign: TextAlign.center),
              const SizedBox(height: 8),
              if (scanner.scanning)
                Text(
                  '${scanner.foundSoFar} archivos de audio en '
                  '${scanner.foldersSoFar} carpetas',
                  style: theme.textTheme.bodyMedium,
                ),
              const SizedBox(height: 4),
              Text(
                scanner.currentFolder,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              if (scanner.unreadable.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'No se pudo leer: '
                  '${scanner.unreadable.map((u) => '${u.$1} (${u.$2})').join(', ')}'
                  ' — se saltea y se sigue con los demás.',
                  textAlign: TextAlign.center,
                  style:
                      theme.textTheme.bodySmall?.copyWith(color: Colors.amber),
                ),
              ],
              const SizedBox(height: 12),
              Text(
                'Solo la primera vez: después la biblioteca abre al instante '
                'y se actualiza sola.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
