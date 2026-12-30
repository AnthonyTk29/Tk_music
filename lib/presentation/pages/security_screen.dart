import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tk_music/core/platform.dart';
import 'package:tk_music/domain/security/security_finding.dart';
import 'package:tk_music/presentation/widgets/app_header.dart';
import 'package:tk_music/presentation/widgets/app_providers.dart';
import 'package:tk_music/presentation/widgets/progress_task_dialog.dart';
import 'package:tk_music/services/dj/music_files.dart'
    show formatFileSize, listDriveInfo;
import 'package:tk_music/services/external_storage_service.dart';
import 'package:tk_music/services/security/quarantine_store.dart';
import 'package:tk_music/services/security/security_platform.dart';
import 'package:tk_music/services/security/security_scanner.dart';
import 'package:tk_music/services/security/security_services.dart';
import 'package:tk_music/services/security/signature_store.dart';
import 'package:tk_music/services/whatsapp_files.dart';

/// Revisión de seguridad: busca audios dañados, programas disfrazados de
/// canción, scripts sueltos y el virus de acceso directo de los pendrives;
/// todo con el motor propio de la app (firmas de virus conocidos y análisis
/// de programas, scripts y apps por dentro), sin antivirus externo. Lo
/// encontrado se puede
/// mandar a cuarentena (Windows), a la Papelera o borrar, y las carpetas
/// escondidas por el virus se pueden volver a mostrar. Nada se toca sin
/// confirmación.
class SecurityScreen extends StatefulWidget {
  const SecurityScreen({
    super.key,
    @visibleForTesting this.platform,
    @visibleForTesting this.quarantine,
    @visibleForTesting this.librarySongs,
    @visibleForTesting this.whatsAppFolder,
    @visibleForTesting this.signatures,
  });

  final SecurityPlatform? platform;
  final QuarantineStore? quarantine;
  final List<({String path, int? durationMs})>? librarySongs;

  /// Para los tests: la carpeta de WhatsApp habilitada.
  final String? whatsAppFolder;

  /// Para los tests: las firmas de virus conocidos.
  final SignatureStore? signatures;

  @override
  State<SecurityScreen> createState() => _SecurityScreenState();
}

class _SecurityScreenState extends State<SecurityScreen> {
  late final SecurityPlatform _platform =
      widget.platform ?? createSecurityPlatform();
  late final QuarantineStore? _quarantine = _platform.supportsQuarantine
      ? (widget.quarantine ?? QuarantineStore())
      : null;

  bool _library = true;
  bool _whatsApp = true;
  String? _whatsAppFolder;
  final _folders = <FolderTarget>[];
  late final SignatureStore _signatures =
      widget.signatures ?? SignatureStore.instance;
  bool _signaturesReady = false;
  bool _updatingSignatures = false;

  SecurityScanner? _scanner;
  SecurityScanProgress? _progress;
  List<SecurityFinding>? _findings;
  final _selected = <SecurityFinding>{};

  bool get _scanning => _scanner != null;

  @override
  void initState() {
    super.initState();
    unawaited(_signatures.load().then((_) {
      if (mounted) setState(() => _signaturesReady = true);
    }));
    if (!isDesktopPlatform) {
      final folder = widget.whatsAppFolder;
      if (folder != null) {
        _whatsAppFolder = folder;
      } else {
        unawaited(WhatsAppLibraryPrefs().rootUri().then((uri) {
          if (mounted) setState(() => _whatsAppFolder = uri);
        }));
      }
    }
  }

  @override
  void dispose() {
    _scanner?.cancel();
    super.dispose();
  }

  List<({String path, int? durationMs})> _songs() {
    final given = widget.librarySongs;
    if (given != null) return given;
    try {
      return [
        for (final song in AppProviders.songOf(context).songs)
          (path: song.filePath, durationMs: song.duration?.inMilliseconds),
      ];
    } catch (_) {
      return const [];
    }
  }

  List<ScanTarget> get _targets => [
        if (_library) LibraryTarget(_songs()),
        if (_whatsApp && _whatsAppFolder != null)
          FolderTarget(_whatsAppFolder!, 'WhatsApp'),
        ..._folders,
      ];

  // ---- Elegir qué revisar ----

  Future<void> _addFolder() async {
    final picked = await ExternalStorageService().pickDirectory();
    if (picked == null || !mounted) return;
    _addTarget(FolderTarget(picked.uri, picked.name));
  }

  void _addTarget(FolderTarget target) {
    if (_folders.any((f) => f.id == target.id)) return;
    setState(() => _folders.add(target));
  }

  // ---- Revisar ----

  Future<void> _scan() async {
    await _signatures.load();
    // Firmas viejas: se intenta bajar las nuevas antes (sin frenar si no
    // hay internet).
    final updated = _signatures.updatedAt;
    if (widget.signatures == null &&
        (updated == null ||
            DateTime.now().difference(updated) > const Duration(days: 3))) {
      unawaited(_updateSignatures(quiet: true));
    }
    final scanner =
        SecurityScanner(_platform, knownMalware: _signatures.lookup);
    setState(() {
      _scanner = scanner;
      _progress = null;
      _findings = null;
      _selected.clear();
    });
    SecurityScanProgress? last;
    await for (final progress in scanner.scan(_targets)) {
      last = progress;
      if (!mounted) return;
      setState(() => _progress = progress);
    }
    if (!mounted) return;
    setState(() {
      _scanner = null;
      _findings = last?.findings ?? const [];
      // Lo peligroso viene marcado para actuar rápido.
      _selected.addAll(_findings!
          .where((f) => f.level == ThreatLevel.danger && !f.isFolder));
    });
  }

  void _stop() => _scanner?.cancel();

  /// Baja las firmas nuevas de virus conocidos.
  Future<void> _updateSignatures({bool quiet = false}) async {
    if (_updatingSignatures) return;
    setState(() => _updatingSignatures = true);
    String message;
    try {
      final added = await _signatures.update();
      message = added == 0
          ? 'Las firmas ya estaban al día.'
          : 'Se sumaron $added firmas de virus nuevos.';
    } on SignatureUpdateException catch (e) {
      message = e.message;
    }
    if (!mounted) return;
    setState(() => _updatingSignatures = false);
    if (!quiet) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  // ---- Pantalla ----

  @override
  Widget build(BuildContext context) {
    final findings = _findings;
    return Scaffold(
      appBar: AppBar(
        title: const AppHeaderTitle(section: 'Revisión de seguridad'),
        actions: [
          if (_quarantine != null)
            IconButton(
              tooltip: 'Cuarentena',
              icon: const Icon(Icons.inventory_2_outlined),
              onPressed: _openQuarantine,
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        children: [
          const _IntroCard(),
          const SizedBox(height: 8),
          _optionsCard(),
          if (_scanning) ...[
            const SizedBox(height: 8),
            _ProgressCard(progress: _progress, onStop: _stop),
          ],
          if (findings != null) ...[
            const SizedBox(height: 8),
            ..._results(findings),
          ],
        ],
      ),
      bottomNavigationBar:
          _selected.isEmpty || _scanning ? null : _actionsBar(),
    );
  }

  Widget _optionsCard() {
    final theme = Theme.of(context);
    final songs = _songs();
    final otherDrives = isDesktopPlatform
        ? [
            for (final drive in listDriveInfo())
              if (drive.readable &&
                  !drive.path.toUpperCase().startsWith('C:') &&
                  !_folders.any((f) => f.id == drive.path))
                drive.path,
          ]
        : const <String>[];
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              child: Text('Qué revisar', style: theme.textTheme.titleSmall),
            ),
            CheckboxListTile(
              value: _library,
              onChanged:
                  _scanning ? null : (v) => setState(() => _library = v!),
              secondary: const Icon(Icons.library_music_outlined),
              title: const Text('Biblioteca'),
              subtitle: Text('${songs.length} canciones'),
            ),
            if (_whatsAppFolder != null)
              CheckboxListTile(
                value: _whatsApp,
                onChanged:
                    _scanning ? null : (v) => setState(() => _whatsApp = v!),
                secondary: const Icon(Icons.chat_outlined),
                title: const Text('Carpeta de WhatsApp'),
                subtitle: const Text('Audios, documentos y todo lo recibido'),
              ),
            for (final folder in _folders)
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(folder.label,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: const Text('Todo lo que tiene, no solo audio'),
                trailing: IconButton(
                  tooltip: 'Quitar',
                  icon: const Icon(Icons.close),
                  onPressed: _scanning
                      ? null
                      : () => setState(() => _folders.remove(folder)),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  OutlinedButton.icon(
                    onPressed: _scanning ? null : _addFolder,
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: const Text('Agregar carpeta o pendrive'),
                  ),
                  for (final drive in otherDrives)
                    ActionChip(
                      avatar: const Icon(Icons.usb, size: 18),
                      label: Text('Disco $drive'),
                      onPressed: _scanning
                          ? null
                          : () =>
                              _addTarget(FolderTarget(drive, 'Disco $drive')),
                    ),
                ],
              ),
            ),
            _EngineTile(
              ready: _signaturesReady,
              count: _signatures.count,
              updatedAt: _signatures.updatedAt,
              updating: _updatingSignatures,
              onUpdate: _scanning ? null : () => _updateSignatures(),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed:
                      _scanning || _targets.isEmpty ? null : () => _scan(),
                  icon: const Icon(Icons.health_and_safety_outlined),
                  label: Text(
                      _findings == null ? 'Revisar ahora' : 'Revisar de nuevo'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _results(List<SecurityFinding> findings) {
    final dangers = findings.where((f) => f.level == ThreatLevel.danger).length;
    final warnings =
        findings.where((f) => f.level == ThreatLevel.warning).length;
    final infos = findings.where((f) => f.level == ThreatLevel.info).length;
    return [
      if (findings.isEmpty)
        Card(
          child: ListTile(
            leading:
                const Icon(Icons.verified_user, color: Colors.green, size: 36),
            title: const Text('Todo en orden'),
            subtitle: const Text(
                'No se encontraron archivos dañados ni sospechosos.'),
          ),
        )
      else
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            if (dangers > 0)
              _CountChip(
                  count: dangers,
                  label: 'peligrosos',
                  level: ThreatLevel.danger),
            if (warnings > 0)
              _CountChip(
                  count: warnings,
                  label: 'a revisar',
                  level: ThreatLevel.warning),
            if (infos > 0)
              _CountChip(
                  count: infos, label: 'avisos', level: ThreatLevel.info),
          ],
        ),
      for (final kind in ThreatKind.values)
        if (findings.any((f) => f.kind == kind))
          _group(kind, findings.where((f) => f.kind == kind).toList()),
    ];
  }

  Widget _group(ThreatKind kind, List<SecurityFinding> items) {
    final theme = Theme.of(context);
    final allMarked = items.every(_selected.contains);
    return Card(
      margin: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            leading: _LevelIcon(level: items.first.level, kind: kind),
            title: Text('${titleFor(kind)} (${items.length})',
                style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(recommendationFor(kind)),
            trailing: Checkbox(
              value: allMarked,
              onChanged: (checked) => setState(() {
                if (checked ?? false) {
                  _selected.addAll(items);
                } else {
                  _selected.removeAll(items);
                }
              }),
            ),
          ),
          const Divider(height: 1),
          for (final finding in items)
            CheckboxListTile(
              value: _selected.contains(finding),
              onChanged: (checked) => setState(() {
                if (checked ?? false) {
                  _selected.add(finding);
                } else {
                  _selected.remove(finding);
                }
              }),
              title: Text(finding.name,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(finding.detail),
                  Text(
                    [
                      finding.location,
                      if (finding.size > 0) formatFileSize(finding.size),
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
              isThreeLine: true,
            ),
        ],
      ),
    );
  }

  Widget _actionsBar() {
    final files = _selected.where((f) => !f.isFolder).toList();
    final folders = _selected.where((f) => f.isFolder).toList();
    return SafeArea(
      child: Material(
        elevation: 8,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                        'Marcados: ${_selected.length}'
                        '${folders.isEmpty ? '' : ' (${folders.length} carpetas)'}',
                        overflow: TextOverflow.ellipsis),
                  ),
                  TextButton(
                    onPressed: () => setState(_selected.clear),
                    child: const Text('Desmarcar'),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                alignment: WrapAlignment.end,
                children: [
                  if (folders.isNotEmpty && _platform.supportsUnhide)
                    OutlinedButton.icon(
                      onPressed: () => _unhide(folders),
                      icon: const Icon(Icons.visibility_outlined),
                      label: const Text('Mostrar carpetas'),
                    ),
                  if (files.isNotEmpty && _quarantine != null)
                    OutlinedButton.icon(
                      onPressed: () => _toQuarantine(files),
                      icon: const Icon(Icons.inventory_2_outlined),
                      label: const Text('Cuarentena'),
                    ),
                  if (files.isNotEmpty)
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                          backgroundColor: Colors.redAccent),
                      onPressed: () => _delete(files),
                      icon: const Icon(Icons.delete_outline),
                      label: Text(isDesktopPlatform ? 'Papelera' : 'Eliminar'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---- Acciones ----

  Future<bool> _confirm({
    required String title,
    required List<SecurityFinding> items,
    required String action,
    required String note,
    required IconData icon,
    Color? color,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: Icon(icon, color: color, size: 40),
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final item in items.take(6))
                Text('•  ${item.name}',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
              if (items.length > 6) Text('… y ${items.length - 6} más'),
              const SizedBox(height: 10),
              Text(note),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: color == null
                ? null
                : FilledButton.styleFrom(backgroundColor: color),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
      ),
    );
    return confirmed == true && mounted;
  }

  Future<void> _delete(List<SecurityFinding> items) async {
    final desktop = isDesktopPlatform;
    if (!await _confirm(
      title: desktop
          ? '¿Mandar ${items.length} a la Papelera?'
          : '¿Eliminar ${items.length} definitivamente?',
      items: items,
      action: desktop ? 'Mandar a la Papelera' : 'Eliminar',
      note: desktop
          ? 'Van a la Papelera de reciclaje de Windows: se pueden recuperar.'
          : 'Se borran del teléfono y no se pueden recuperar. Android puede '
              'pedirte que lo confirmes otra vez.',
      icon: Icons.delete_forever,
      color: Colors.redAccent,
    )) {
      return;
    }
    if (!mounted) return;
    // Los de la biblioteca de Android se borran juntos: el sistema pide
    // una sola confirmación para todos.
    final steps = desktop
        ? [
            for (final item in items) [item]
          ]
        : [
            for (final item in items)
              if (item.id.startsWith('content://')) [item],
            if (items.any((i) => !i.id.startsWith('content://')))
              [
                for (final i in items)
                  if (!i.id.startsWith('content://')) i
              ],
          ];
    final done = <SecurityFinding>{};
    final results = await runWithProgressDialog<List<SecurityFinding>>(
      context,
      title: desktop ? 'Mandando a la Papelera…' : 'Eliminando…',
      icon: Icons.delete_outline,
      items: steps,
      labelOf: (step) =>
          step.length == 1 ? step.single.name : '${step.length} canciones',
      step: (step) async {
        final deleted =
            await _platform.delete([for (final item in step) item.id]);
        done.addAll(step.where((item) => deleted.contains(item.id)));
        if (step.any((item) => !deleted.contains(item.id))) {
          throw Exception('no se pudo');
        }
      },
    );
    await _afterAction(
      done: done,
      total: items.length,
      doneTitle: desktop ? 'a la Papelera' : 'eliminados',
      failures: [
        for (final item in items)
          if (!done.contains(item)) item.name,
      ],
      failureNote: 'Puede que estén en uso, que no haya permiso o que no los '
          'hayas confirmado.',
    );
    if (!mounted) return;
    if (results.isNotEmpty && done.any((f) => !f.id.startsWith('content://'))) {
      try {
        await AppProviders.songOf(context).loadSongs();
      } catch (_) {}
    }
  }

  Future<void> _toQuarantine(List<SecurityFinding> items) async {
    final quarantine = _quarantine!;
    if (!await _confirm(
      title: '¿Mandar ${items.length} a cuarentena?',
      items: items,
      action: 'Mandar a cuarentena',
      note: 'Se sacan de donde están y se guardan en una carpeta de la app, '
          'donde no se pueden abrir. Desde "Cuarentena" (arriba) se pueden '
          'restaurar o mandar a la Papelera.',
      icon: Icons.inventory_2_outlined,
    )) {
      return;
    }
    if (!mounted) return;
    final done = <SecurityFinding>{};
    await runWithProgressDialog<SecurityFinding>(
      context,
      title: 'Mandando a cuarentena…',
      icon: Icons.inventory_2_outlined,
      items: items,
      labelOf: (item) => item.name,
      step: (item) async {
        if (!await quarantine.add(item.id, reason: item.detail)) {
          throw Exception('no se pudo');
        }
        done.add(item);
      },
    );
    await _afterAction(
      done: done,
      total: items.length,
      doneTitle: 'en cuarentena',
      failures: [
        for (final item in items)
          if (!done.contains(item)) item.name,
      ],
      failureNote: 'Puede que estén en uso o que no haya permiso.',
    );
  }

  Future<void> _unhide(List<SecurityFinding> folders) async {
    if (!await _confirm(
      title: '¿Mostrar ${folders.length} carpetas?',
      items: folders,
      action: 'Mostrar',
      note: 'Se les saca lo de "oculta" y "de sistema" (a ellas y a lo que '
          'tienen adentro), así vuelven a verse en el Explorador.',
      icon: Icons.visibility_outlined,
    )) {
      return;
    }
    if (!mounted) return;
    final done = <SecurityFinding>{};
    await runWithProgressDialog<SecurityFinding>(
      context,
      title: 'Mostrando carpetas…',
      icon: Icons.visibility_outlined,
      items: folders,
      labelOf: (item) => item.name,
      step: (item) async {
        if (!await _platform.unhide(item.id)) throw Exception('no se pudo');
        done.add(item);
      },
    );
    await _afterAction(
      done: done,
      total: folders.length,
      doneTitle: 'visibles de nuevo',
      failures: [
        for (final item in folders)
          if (!done.contains(item)) item.name,
      ],
      failureNote: 'Puede que el pendrive esté protegido contra escritura.',
    );
  }

  Future<void> _afterAction({
    required Set<SecurityFinding> done,
    required int total,
    required String doneTitle,
    required List<String> failures,
    required String failureNote,
  }) async {
    if (!mounted) return;
    setState(() {
      _findings = [
        for (final f in _findings ?? const <SecurityFinding>[])
          if (!done.contains(f)) f,
      ];
      _selected.removeAll(done);
    });
    final ok = failures.isEmpty;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        icon: Icon(ok ? Icons.check_circle : Icons.warning_amber,
            color: ok ? Colors.green : Colors.amber, size: 40),
        title: Text(ok
            ? 'Listo: ${done.length} $doneTitle'
            : '${done.length} de $total $doneTitle'),
        content: failures.isEmpty
            ? null
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('No se pudo con:'),
                    for (final name in failures.take(6)) Text('•  $name'),
                    if (failures.length > 6)
                      Text('… y ${failures.length - 6} más'),
                    const SizedBox(height: 8),
                    Text(failureNote),
                  ],
                ),
              ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Aceptar'),
          ),
        ],
      ),
    );
  }

  Future<void> _openQuarantine() async {
    final quarantine = _quarantine;
    if (quarantine == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _QuarantineSheet(
        store: quarantine,
        recycle: _platform.delete,
      ),
    );
  }
}

class _IntroCard extends StatelessWidget {
  const _IntroCard();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.health_and_safety,
                size: 40, color: theme.colorScheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Busca audios dañados o incompletos, programas disfrazados de '
                'canción (como "tema.mp3.exe"), scripts sospechosos y el virus '
                'de acceso directo que esconde tus carpetas en los pendrives.'
                ' Todo lo hace el motor propio de la app, sin depender de '
                'ningún antivirus: reconoce virus conocidos por su huella y '
                'mira por dentro programas, scripts y apps para ver si hacen '
                'cosas de virus. Nada se borra sin que lo confirmes.',
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProgressCard extends StatelessWidget {
  const _ProgressCard({required this.progress, required this.onStop});

  final SecurityScanProgress? progress;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = progress;
    final fraction = p?.fraction;
    final phase = switch (p?.phase) {
      null || SecurityScanPhase.listing => 'Buscando archivos…',
      SecurityScanPhase.inspecting =>
        'Revisando archivos (huellas y programas por dentro)…',
      SecurityScanPhase.measuring => 'Revisando que los audios se puedan leer…',
      SecurityScanPhase.done => 'Terminando…',
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(phase, style: theme.textTheme.titleSmall),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: fraction, minHeight: 10),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(p == null
                      ? ''
                      : p.total == 0
                          ? '${p.done} archivos encontrados'
                          : '${p.done} de ${p.total}'),
                ),
                if (fraction != null)
                  Text('${(fraction * 100).round()} %',
                      style: const TextStyle(fontWeight: FontWeight.w800)),
              ],
            ),
            const SizedBox(height: 4),
            Text(p?.current ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: onStop,
                icon: const Icon(Icons.stop),
                label: const Text('Detener'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Color _levelColor(ThreatLevel level) => switch (level) {
      ThreatLevel.danger => Colors.redAccent,
      ThreatLevel.warning => Colors.amber,
      ThreatLevel.info => Colors.lightBlueAccent,
    };

class _LevelIcon extends StatelessWidget {
  const _LevelIcon({required this.level, required this.kind});

  final ThreatLevel level;
  final ThreatKind kind;

  @override
  Widget build(BuildContext context) {
    final icon = switch (kind) {
      ThreatKind.damaged => Icons.broken_image_outlined,
      ThreatKind.disguisedExecutable => Icons.pest_control,
      ThreatKind.dangerousFile => Icons.gpp_maybe_outlined,
      ThreatKind.shortcutVirus => Icons.link_off,
      ThreatKind.autorun => Icons.usb_off,
      ThreatKind.hiddenFolder => Icons.folder_off_outlined,
      ThreatKind.knownMalware => Icons.coronavirus_outlined,
      ThreatKind.suspiciousProgram => Icons.bug_report_outlined,
      ThreatKind.suspiciousScript => Icons.code_off,
      ThreatKind.suspiciousApp => Icons.phonelink_erase,
      ThreatKind.wrongFormat => Icons.swap_horiz,
    };
    return Icon(icon, color: _levelColor(level), size: 30);
  }
}

class _CountChip extends StatelessWidget {
  const _CountChip(
      {required this.count, required this.label, required this.level});

  final int count;
  final String label;
  final ThreatLevel level;

  @override
  Widget build(BuildContext context) {
    final color = _levelColor(level);
    return Chip(
      avatar: CircleAvatar(backgroundColor: color, radius: 6),
      label: Text('$count $label'),
      side: BorderSide(color: color),
    );
  }
}

/// Lo que está en cuarentena: restaurar o mandar a la Papelera.
class _QuarantineSheet extends StatefulWidget {
  const _QuarantineSheet({required this.store, required this.recycle});

  final QuarantineStore store;
  final Future<Set<String>> Function(List<String> ids) recycle;

  @override
  State<_QuarantineSheet> createState() => _QuarantineSheetState();
}

class _QuarantineSheetState extends State<_QuarantineSheet> {
  late Future<List<QuarantineItem>> _items = widget.store.items();

  void _reload() => setState(() => _items = widget.store.items());

  Future<void> _restore(QuarantineItem item) async {
    final restored = await widget.store.restore(item);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(restored == null
            ? 'No se pudo restaurar ${item.name}.'
            : 'Restaurado en $restored')));
    _reload();
  }

  Future<void> _recycle(QuarantineItem item) async {
    final done = await widget.recycle([item.storedPath]);
    if (done.contains(item.storedPath)) await widget.store.forget(item);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(done.isEmpty
            ? 'No se pudo mandar ${item.name} a la Papelera.'
            : '${item.name} está en la Papelera.')));
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.7,
        child: FutureBuilder<List<QuarantineItem>>(
          future: _items,
          builder: (context, snapshot) {
            final items = snapshot.data ?? const <QuarantineItem>[];
            return Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.inventory_2_outlined),
                  title: const Text('Cuarentena'),
                  subtitle: Text(items.isEmpty
                      ? 'No hay nada en cuarentena.'
                      : '${items.length} archivos guardados sin poder abrirse.'),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView(
                    children: [
                      for (final item in items)
                        ListTile(
                          title: Text(item.name,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            '${item.reason}\nEstaba en ${item.originalPath}',
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                          isThreeLine: true,
                          trailing: Wrap(
                            children: [
                              IconButton(
                                tooltip: 'Restaurar a su lugar',
                                icon: const Icon(Icons.restore),
                                onPressed: () => _restore(item),
                              ),
                              IconButton(
                                tooltip: 'Mandar a la Papelera',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () => _recycle(item),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// El motor propio: cuántas firmas de virus conocidos tiene y botón para
/// bajar las nuevas.
class _EngineTile extends StatelessWidget {
  const _EngineTile({
    required this.ready,
    required this.count,
    required this.updatedAt,
    required this.updating,
    required this.onUpdate,
  });

  final bool ready;
  final int count;
  final DateTime? updatedAt;
  final bool updating;
  final VoidCallback? onUpdate;

  @override
  Widget build(BuildContext context) {
    final updated = updatedAt;
    final when = updated == null
        ? 'base incluida en la app'
        : 'actualizadas el ${updated.day.toString().padLeft(2, '0')}/'
            '${updated.month.toString().padLeft(2, '0')}/${updated.year}';
    return ListTile(
      leading: const Icon(Icons.shield_outlined),
      title: const Text('Motor propio de TK Music'),
      subtitle: Text(ready
          ? '$count firmas de virus conocidos · $when. También mira por '
              'dentro programas, scripts y apps.'
          : 'Cargando firmas…'),
      isThreeLine: true,
      trailing: updating
          ? const SizedBox(
              width: 24, height: 24, child: CircularProgressIndicator())
          : IconButton(
              tooltip: 'Actualizar firmas',
              icon: const Icon(Icons.cloud_download_outlined),
              onPressed: onUpdate,
            ),
    );
  }
}
