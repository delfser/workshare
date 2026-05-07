import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../models/catalog_entry.dart';
import '../providers/auth_provider.dart';
import 'barcode_scan_screen.dart';
import '../services/catalog_service.dart';
import '../utils/app_notice.dart';
import '../utils/error_mapper.dart';
import '../utils/validators.dart';

class CatalogEntryFormScreen extends StatefulWidget {
  const CatalogEntryFormScreen({super.key, this.entry});

  final CatalogEntry? entry;

  @override
  State<CatalogEntryFormScreen> createState() => _CatalogEntryFormScreenState();
}

class _CatalogEntryFormScreenState extends State<CatalogEntryFormScreen> {
  static const _units = ['stk', 'm', 'cm', 'pkg', 'set'];

  final _formKey = GlobalKey<FormState>();
  final _service = CatalogService();
  final _picker = ImagePicker();

  late final TextEditingController _nameCtrl;
  late final TextEditingController _barcodeCtrl;
  late final TextEditingController _categoryCtrl;
  late String _selectedUnit;
  bool _isActive = true;
  bool _busy = false;

  bool get _isEdit => widget.entry != null;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.entry?.name ?? '');
    _barcodeCtrl = TextEditingController(text: widget.entry?.barcode ?? '');
    _categoryCtrl = TextEditingController(text: widget.entry?.category ?? '');
    _selectedUnit =
        _units.contains(widget.entry?.unit) ? widget.entry!.unit : 'stk';
    _isActive = widget.entry?.isActive ?? true;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _barcodeCtrl.dispose();
    _categoryCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final user = context.read<AuthProvider>().user;
    if (user == null) return;

    setState(() => _busy = true);
    try {
      var queuedOffline = false;
      if (_isEdit) {
        await _service
            .updateEntry(
          entryId: widget.entry!.id,
          name: _nameCtrl.text,
          unit: _selectedUnit,
          barcode: _barcodeCtrl.text,
          category: _categoryCtrl.text,
          companyId: widget.entry!.companyId,
          isActive: _isActive,
        )
            .timeout(
          const Duration(milliseconds: 1200),
          onTimeout: () {
            queuedOffline = true;
          },
        );
      } else {
        final defaultCompanyId =
            await _service.getDefaultCompanyIdForUser(user.uid);
        final defaultWorkgroupId = defaultCompanyId == null
            ? await _service.getDefaultWorkgroupIdForUser(user.uid)
            : null;
        await _service
            .createEntry(
          name: _nameCtrl.text,
          unit: _selectedUnit,
          barcode: _barcodeCtrl.text,
          category: _categoryCtrl.text,
          createdBy: user.uid,
          workgroupId: defaultWorkgroupId,
          companyId: defaultCompanyId,
        )
            .timeout(
          const Duration(milliseconds: 1200),
          onTimeout: () {
            queuedOffline = true;
          },
        );
      }
      if (mounted) {
        Navigator.pop(context);
        showAppNotice(
          context,
          queuedOffline
              ? 'Offline gespeichert. Sync folgt automatisch.'
              : (_isEdit
                  ? 'Katalogeintrag wurde aktualisiert.'
                  : 'Katalogeintrag wurde erstellt.'),
          type: AppNoticeType.success,
        );
      }
    } catch (e) {
      if (!mounted) return;
      showAppNotice(
        context,
        friendlyErrorMessage(e,
            fallback: 'Katalogeintrag konnte nicht gespeichert werden.'),
        type: AppNoticeType.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    if (!_isEdit) return;
    setState(() => _busy = true);
    try {
      await _service.deleteEntry(widget.entry!.id);
      if (mounted) {
        Navigator.pop(context);
        showAppNotice(context, 'Katalogeintrag wurde gelöscht.',
            type: AppNoticeType.success);
      }
    } catch (e) {
      if (!mounted) return;
      showAppNotice(
        context,
        friendlyErrorMessage(e,
            fallback: 'Katalogeintrag konnte nicht gelöscht werden.'),
        type: AppNoticeType.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _scanBarcode() async {
    final value = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const BarcodeScanScreen()),
    );
    if (!mounted || value == null || value.trim().isEmpty) return;
    setState(() => _barcodeCtrl.text = value.trim());
  }

  Future<void> _scanLabelForName() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Foto aufnehmen'),
              onTap: () => Navigator.of(sheetContext).pop(ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Aus Galerie waehlen'),
              onTap: () => Navigator.of(sheetContext).pop(ImageSource.gallery),
            ),
          ],
        ),
      ),
    );

    if (!mounted || source == null) return;

    try {
      final image = await _picker.pickImage(
        source: source,
        imageQuality: 95,
        maxWidth: 2600,
        maxHeight: 2600,
      );
      if (!mounted || image == null) return;

      final candidates = await _extractLabelCandidates(image.path);
      if (!mounted) return;
      if (candidates.isEmpty) {
        showAppNotice(
          context,
          'Kein passender Text auf dem Label erkannt.',
          type: AppNoticeType.info,
        );
        return;
      }

      final selected = await _pickCandidate(candidates);
      if (!mounted || selected == null) return;
      setState(() => _nameCtrl.text = selected);
      showAppNotice(
        context,
        'Bezeichnung uebernommen.',
        type: AppNoticeType.success,
      );
    } catch (e) {
      if (!mounted) return;
      showAppNotice(
        context,
        friendlyErrorMessage(
          e,
          fallback: 'Label konnte nicht ausgewertet werden.',
        ),
        type: AppNoticeType.error,
      );
    }
  }

  Future<List<String>> _extractLabelCandidates(String imagePath) async {
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final input = InputImage.fromFilePath(imagePath);
      final result = await recognizer.processImage(input);
      final seen = <String>{};
      final output = <String>[];

      for (final block in result.blocks) {
        for (final line in block.lines) {
          final cleaned = line.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          if (cleaned.length < 3) continue;
          if (!RegExp(r'[A-Za-z0-9]').hasMatch(cleaned)) continue;

          final key = cleaned.toLowerCase();
          if (seen.contains(key)) continue;
          seen.add(key);
          output.add(cleaned);
        }
      }
      return output;
    } finally {
      await recognizer.close();
    }
  }

  Future<String?> _pickCandidate(List<String> candidates) async {
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Text fuer Bezeichnung auswaehlen'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: candidates.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final text = candidates[index];
              return ListTile(
                dense: true,
                title: Text(text),
                onTap: () => Navigator.of(dialogContext).pop(text),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Abbrechen'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final keyboardInset = MediaQuery.of(context).viewInsets.bottom;

    return Scaffold(
      appBar: AppBar(
        title: Text(
            _isEdit ? 'Katalogeintrag bearbeiten' : 'Katalogeintrag anlegen'),
        actions: [
          if (_isEdit)
            IconButton(
                onPressed: _busy ? null : _delete,
                icon: const Icon(Icons.delete_outline)),
        ],
      ),
      body: IgnorePointer(
        ignoring: _busy,
        child: SafeArea(
          child: Form(
            key: _formKey,
            child: ListView(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + keyboardInset),
              children: [
                TextFormField(
                  controller: _nameCtrl,
                  decoration: InputDecoration(
                    labelText: 'Name',
                    suffixIcon: IconButton(
                      tooltip: 'Label fotografieren',
                      onPressed: _busy ? null : _scanLabelForName,
                      icon: const Icon(Icons.document_scanner_outlined),
                    ),
                  ),
                  validator: (v) => Validators.requiredText(v, label: 'Name'),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _selectedUnit,
                  decoration:
                      const InputDecoration(labelText: 'Standard-Einheit'),
                  items: _units
                      .map((u) =>
                          DropdownMenuItem<String>(value: u, child: Text(u)))
                      .toList(),
                  onChanged: (value) {
                    if (value != null) setState(() => _selectedUnit = value);
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _barcodeCtrl,
                  decoration: InputDecoration(
                    labelText: 'Barcode (optional)',
                    suffixIcon: IconButton(
                      tooltip: 'Barcode scannen',
                      onPressed: _busy ? null : _scanBarcode,
                      icon: const Icon(Icons.qr_code_scanner),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _categoryCtrl,
                  decoration:
                      const InputDecoration(labelText: 'Kategorie (optional)'),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  value: _isActive,
                  onChanged: (v) => setState(() => _isActive = v),
                  title: const Text('Aktiv'),
                  contentPadding: EdgeInsets.zero,
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _save,
                    child: Text(_isEdit ? 'Speichern' : 'Anlegen'),
                  ),
                ),
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Center(child: CircularProgressIndicator()),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
