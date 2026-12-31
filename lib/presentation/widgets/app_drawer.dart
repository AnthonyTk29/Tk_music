import 'package:flutter/material.dart';

import 'package:tk_music/core/platform.dart';
import 'package:tk_music/presentation/pages/settings_screen.dart';
import 'package:tk_music/presentation/pages/about_screen.dart';
import 'package:tk_music/presentation/pages/automix_screen.dart';
import 'package:tk_music/services/desktop_hooks.dart';
import 'package:tk_music/presentation/pages/equalizer_screen.dart';
import 'package:tk_music/presentation/pages/external_storage_screen.dart';
import 'package:tk_music/presentation/pages/help_screen.dart';
import 'package:tk_music/presentation/navigation/open_broadcast.dart';
import 'package:tk_music/presentation/pages/party_sync_screen.dart';
import 'package:tk_music/presentation/pages/playlists_tab.dart';
import 'package:tk_music/presentation/pages/security_screen.dart';
import 'package:tk_music/presentation/pages/whatsapp_import_screen.dart';
import 'package:tk_music/presentation/widgets/app_header.dart';
import 'package:tk_music/presentation/widgets/app_logo.dart';
import 'package:tk_music/presentation/widgets/app_providers.dart';

/// Menú lateral con las secciones que no entran cómodas en la barra
/// inferior (Playlists, fuentes de música externas). La navegación
/// principal (Principal/Buscar/Biblioteca/Favoritos) se queda abajo porque
/// son las pestañas de uso diario.
class AppDrawer extends StatelessWidget {
  const AppDrawer({super.key});

  @override
  Widget build(BuildContext context) {
    final profile = AppProviders.profileOf(context).activeProfile;
    final theme = Theme.of(context);

    return Drawer(
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
              child: Row(
                children: [
                  const AppLogo(size: 34),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('TK Music', style: theme.textTheme.titleMedium),
                        if (profile != null)
                          Text(
                            profile.name,
                            style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            // Las opciones se desplazan: en ventanas bajas (desktop) o
            // teléfonos chicos no entran todas y desbordaban la pantalla.
            Expanded(
              child: ListView(
                padding: EdgeInsets.zero,
                children: [
                  ListTile(
                    leading: const Icon(Icons.queue_music_outlined),
                    title: const Text('Listas de reproducción'),
                    onTap: () => _push(context, const PlaylistsTab()),
                  ),
                  // iOS no deja leer pendrives ni archivos de otras apps.
                  if (!isIosPlatform)
                    ListTile(
                      leading: const Icon(Icons.usb),
                      title: const Text('Almacenamiento externo'),
                      subtitle: Text(isDesktopPlatform
                          ? 'Música de un pendrive o disco externo'
                          : 'Música de un pendrive (USB-OTG)'),
                      onTap: () =>
                          _push(context, const ExternalStorageScreen()),
                    ),
                  // Solo en Android: en la PC los audios de WhatsApp
                  // se pueden sumar copiándolos a la carpeta de música.
                  if (isAndroidPlatform)
                    ListTile(
                      leading: const Icon(Icons.chat_outlined),
                      title: const Text('Audios de WhatsApp'),
                      subtitle:
                          const Text('Ver, pasar a la biblioteca y borrar'),
                      onTap: () => _push(context, const WhatsAppImportScreen()),
                    ),
                  ListTile(
                    leading: const Icon(Icons.auto_mode),
                    title: const Text('Mezclador automático'),
                    subtitle: const Text(
                        'Mezcla sola, con fundido y control de volumen'),
                    onTap: () => _push(context, const AutomixScreen()),
                  ),
                  // Solo en la PC: dos decks, mezclador y plato necesitan
                  // pantalla grande y mouse/teclado.
                  if (isDesktopPlatform)
                    ListTile(
                      leading: const Icon(Icons.album_outlined),
                      title: const Text('Modo DJ'),
                      subtitle: const Text(
                          'Dos decks, bucles, puntos, sincronía y grabación'),
                      onTap: () {
                        final open = DesktopHooks.openDj;
                        Navigator.of(context).pop();
                        if (open != null) open(context);
                      },
                    ),
                  ListTile(
                    leading: const Icon(Icons.speaker_group),
                    title: const Text('Sincronizar con otro dispositivo'),
                    subtitle: Text(supportsBluetoothSync
                        ? 'Misma música a la vez por Wi-Fi o Bluetooth'
                        : 'Misma música a la vez por Wi-Fi'),
                    onTap: () => _push(context, const PartySyncScreen()),
                  ),
                  if (supportsLiveAudio)
                    ListTile(
                      leading: const Icon(Icons.cell_tower),
                      title: const Text('Transmitir sonido'),
                      subtitle: const Text(
                          'Enlaza dispositivos y transmite lo que suena'),
                      onTap: () {
                        final nav = Navigator.of(context);
                        nav.pop();
                        openBroadcastScreen(nav);
                      },
                    ),
                  if (hasEqualizer)
                    ListTile(
                      leading: const Icon(Icons.equalizer),
                      title: const Text('Ecualizador'),
                      subtitle:
                          const Text('Graves, medios y agudos de lo que suena'),
                      onTap: () => _push(context, const EqualizerScreen()),
                    ),
                  // iOS aísla cada app: no hay archivos ajenos que revisar.
                  if (!isIosPlatform)
                    ListTile(
                      leading: const Icon(Icons.health_and_safety_outlined),
                      title: const Text('Revisión de seguridad'),
                      subtitle: const Text(
                          'Archivos dañados, programas disfrazados y virus'),
                      onTap: () => _push(context, const SecurityScreen()),
                    ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.settings_outlined),
                    title: const Text('Ajustes'),
                    subtitle:
                        const Text('Volumen parejo, fundido, letras, colores'),
                    onTap: () => _push(context, const SettingsScreen()),
                  ),
                  ListTile(
                    leading: const Icon(Icons.help_outline),
                    title: const Text('Guía de uso'),
                    onTap: () => _push(context, const HelpScreen()),
                  ),
                  ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: const Text('Acerca de'),
                    onTap: () => _push(context, const AboutScreen()),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _push(BuildContext context, Widget screen) {
    Navigator.of(context).pop();
    // Playlists no trae su propio Scaffold/AppBar (vive embebida en la
    // pestaña de siempre), así que se le agrega acá al navegarla desde el
    // drawer.
    final wrapped = screen is PlaylistsTab
        ? Scaffold(
            appBar: AppBar(
                title: const AppHeaderTitle(section: 'Listas de reproducción')),
            body: screen,
          )
        : screen;
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => wrapped),
    );
  }
}
